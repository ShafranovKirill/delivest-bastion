defmodule Bastion.Nodes.PlacementManagement do
  import Ecto.Query
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.{Node, Placement}
  alias Bastion.Repo

  def create_placement(instance_id, node_id, project_name, port) do
    with {:ok, instance_id} <- Ecto.UUID.cast(instance_id),
         {:ok, node_id} <- Ecto.UUID.cast(node_id) do
      Repo.transaction(fn -> insert_placement(instance_id, node_id, project_name, port) end)
      |> case do
        {:ok, placement} ->
          Bastion.Nodes.Events.broadcast()
          {:ok, placement}

        error ->
          error
      end
    else
      _ -> {:error, :invalid_target}
    end
  end

  def prepare_instance(node_id, instance_id, name, hosts, project_name, port)
      when is_binary(name) and is_map(hosts) do
    with {:ok, node_id} <- Ecto.UUID.cast(node_id),
         {:ok, instance_id} <- Ecto.UUID.cast(instance_id) do
      Repo.transaction(fn ->
        _node = Repo.get(Node, node_id) || Repo.rollback(:node_not_found)
        if Repo.get(Instance, instance_id), do: Repo.rollback(:already_registered)

        changeset =
          %Instance{id: instance_id, transport: "node"}
          |> Instance.register_changeset(%{"name" => String.trim(name), "hosts" => hosts})
          |> Ecto.Changeset.unique_constraint(:id, name: :instances_pkey)

        case Repo.insert(changeset) do
          {:ok, _instance} -> :ok
          {:error, changeset} -> Repo.rollback(changeset)
        end

        insert_placement(instance_id, node_id, project_name, port)
      end)
      |> case do
        {:ok, placement} ->
          Bastion.Nodes.Events.broadcast()
          {:ok, placement}

        error ->
          error
      end
    else
      _ -> {:error, :invalid_target}
    end
  end

  def prepare_instance(_, _, _, _, _, _), do: {:error, :invalid_input}

  defp insert_placement(instance_id, node_id, project_name, port) do
    instance =
      Repo.one(from i in Instance, where: i.id == ^instance_id, lock: "FOR UPDATE") ||
        Repo.rollback(:instance_not_found)

    if instance.transport != "node", do: Repo.rollback(:legacy_conversion_out_of_scope)

    node =
      Repo.one(from n in Node, where: n.id == ^node_id, lock: "FOR UPDATE") ||
        Repo.rollback(:node_not_found)

    if node.maintenance, do: Repo.rollback(:node_in_maintenance)

    existing =
      Repo.one(from p in Placement, where: p.instance_id == ^instance.id and p.state == "active")

    if existing, do: Repo.rollback(:already_placed)

    revision =
      (Repo.one(
         from p in Placement, where: p.instance_id == ^instance.id, select: max(p.revision)
       ) || 0) + 1

    changeset =
      %Placement{instance_id: instance.id, node_id: node.id}
      |> Placement.changeset(%{
        revision: revision,
        project_name: project_name,
        gateway_port: port,
        state: "active"
      })

    placement =
      case Repo.insert(changeset) do
        {:ok, placement} -> placement
        {:error, changeset} -> Repo.rollback(changeset)
      end

    placement
  end
end
