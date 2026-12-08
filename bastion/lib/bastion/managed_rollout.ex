defmodule Bastion.ManagedRollout do
  @moduledoc "Persistent sequential updates of a fixed set of managed installations."

  import Ecto.Query

  alias Bastion.{ManagedUpdates, Nodes, Repo}
  alias Bastion.Instances.Instance
  alias Bastion.ManagedRollout.{Item, Rollout, Worker}
  alias Bastion.Nodes.{Operation, Placement}
  alias Bastion.Releases.Managed

  def latest do
    Repo.one(
      from r in Rollout,
        order_by: [desc: r.inserted_at],
        limit: 1,
        preload: [items: [:instance, :operation]]
    )
  end

  def current do
    active =
      Repo.one(from r in Rollout, where: r.status == "running", limit: 1) ||
        Repo.one(
          from r in Rollout,
            where: r.status == "paused",
            order_by: [desc: r.inserted_at],
            limit: 1
        )

    if active, do: get(active.id), else: latest()
  end

  def running do
    Repo.one(from r in Rollout, where: r.status == "running", limit: 1)
  end

  @doc "Installations eligible for the pinned release, independent of the list page's search."
  def eligible_targets(release) do
    with {:ok, release} <- ManagedUpdates.resolve(release) do
      busy =
        Repo.all(
          from o in Operation,
            where:
              not is_nil(o.instance_id) and
                o.status in ~w(pending running waiting_external unknown),
            select: o.instance_id
        )
        |> MapSet.new()

      targets =
        Nodes.active_placements()
        |> Enum.flat_map(fn {_id, placement} ->
          case {placement.instance, placement} do
            {%Instance{transport: "node"} = instance,
             %Placement{observed_state: "running", observed_release: version, node: node}}
            when is_binary(version) ->
              if not node.maintenance and not MapSet.member?(busy, instance.id) and
                   ManagedUpdates.source_compatible?(release, version),
                 do: [instance],
                 else: []

            _ ->
              []
          end
        end)
        |> Enum.sort_by(&String.downcase(&1.name))

      {:ok, targets}
    end
  end

  def get(id), do: Repo.get(Rollout, id) |> Repo.preload(items: [:instance, :operation])

  def start(ids, canary_id, requested_by, release \\ nil)

  def start(ids, canary_id, requested_by, release)
      when is_list(ids) and is_binary(requested_by) do
    with {:ok, release} <- ManagedUpdates.resolve(release),
         {:ok, ids} <- select_candidates(ids, canary_id, release) do
      result =
        Repo.transaction(fn ->
          if Repo.exists?(from r in Rollout, where: r.status in ["running", "paused"]),
            do: Repo.rollback(:already_running)

          rollout =
            %Rollout{
              version: release.version,
              url: release.url,
              sha256: release.sha256,
              base_version: release[:base_version],
              requested_by: requested_by
            }
            |> Ecto.Changeset.change()
            |> Ecto.Changeset.unique_constraint(:status, name: :managed_rollouts_one_running)
            |> Repo.insert()
            |> case do
              {:ok, rollout} -> rollout
              {:error, _} -> Repo.rollback(:already_running)
            end

          ids
          |> Enum.with_index()
          |> Enum.each(fn {id, position} ->
            Repo.insert!(%Item{rollout_id: rollout.id, instance_id: id, position: position})
          end)

          Oban.insert!(Worker.new(%{"rollout_id" => rollout.id}))
          rollout
        end)

      case result do
        {:ok, rollout} -> {:ok, get(rollout.id)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def start(_, _, _, _), do: {:error, :invalid_selection}

  def pause(id, actor) when is_binary(actor) do
    Repo.transaction(fn ->
      rollout =
        Repo.one(from r in Rollout, where: r.id == ^id, lock: "FOR UPDATE") ||
          Repo.rollback(:not_found)

      if rollout.status != "running", do: Repo.rollback(:not_running)

      rollout
      |> Ecto.Changeset.change(status: "paused", paused_reason: "Приостановлено: #{actor}")
      |> Repo.update!()
    end)
  end

  def pause(_, _), do: {:error, :invalid_request}

  def resume(id, requested_by) when is_binary(requested_by) do
    Repo.transaction(fn ->
      rollout =
        Repo.one(from r in Rollout, where: r.id == ^id, lock: "FOR UPDATE") ||
          Repo.rollback(:not_found)

      if rollout.status != "paused", do: Repo.rollback(:not_paused)

      if Repo.exists?(from r in Rollout, where: r.status == "running"),
        do: Repo.rollback(:already_running)

      rollout
      |> Ecto.Changeset.change(status: "running", paused_reason: nil, requested_by: requested_by)
      |> Repo.update!()

      # A failed item is retried. A command whose result is unknown keeps its ID.
      Repo.update_all(
        from(i in Item, where: i.rollout_id == ^id and i.status == "error"),
        set: [status: "pending", operation_id: nil, error: nil]
      )

      Oban.insert!(Worker.new(%{"rollout_id" => id}))
    end)
  end

  def advance(id) do
    verify_legacy_base(id)

    result =
      Repo.transaction(fn ->
        rollout = Repo.one(from r in Rollout, where: r.id == ^id, lock: "FOR UPDATE")

        if is_nil(rollout) or rollout.status != "running",
          do: :inactive,
          else: advance_locked(rollout)
      end)

    case result do
      {:ok, {:dispatch, operation}} ->
        Nodes.dispatch_operation(operation)
        :ok

      {:ok, _} ->
        :ok

      {:error, {:dispatch_failed, reason}} ->
        pause_dispatch_failure(id, reason)

      {:error, reason} ->
        {:error, reason}
    end
  end

  def reconcile_paused do
    Repo.all(from r in Rollout, where: r.status == "paused")
    |> Enum.each(fn rollout ->
      Repo.transaction(fn ->
        current = Repo.one!(from r in Rollout, where: r.id == ^rollout.id, lock: "FOR UPDATE")

        if current.status == "paused" do
          item =
            Repo.one(
              from i in Item,
                where: i.rollout_id == ^current.id and i.status in ["running", "unknown"],
                limit: 1,
                lock: "FOR UPDATE"
            )

          if item do
            operation = Repo.get!(Bastion.Nodes.Operation, item.operation_id)

            case operation.status do
              "ok" ->
                item |> Ecto.Changeset.change(status: "ok") |> Repo.update!()

              "error" ->
                item
                |> Ecto.Changeset.change(status: "error", error: inspect(operation.result))
                |> Repo.update!()

              "unknown" ->
                item |> Ecto.Changeset.change(status: "unknown") |> Repo.update!()

              _ ->
                :ok
            end
          end
        end
      end)
    end)

    :ok
  end

  defp advance_locked(rollout) do
    item =
      Repo.one(
        from i in Item,
          where: i.rollout_id == ^rollout.id and i.status in ["pending", "running", "unknown"],
          order_by: [asc: i.position],
          limit: 1,
          lock: "FOR UPDATE"
      )

    case item do
      nil ->
        rollout |> Ecto.Changeset.change(status: "done") |> Repo.update!()
        :done

      %Item{status: "pending"} ->
        dispatch_item(rollout, item)

      %Item{} ->
        reconcile_item(rollout, item)
    end
  end

  # Previously saved plans have a pinned URL and checksum, but no verified source version.
  defp verify_legacy_base(id) do
    query =
      from r in Rollout,
        as: :rollout,
        where: r.id == ^id and r.status == "running" and is_nil(r.base_version)

    rollout =
      Repo.one(
        from r in query,
          where:
            exists(
              from i in Item,
                where: i.rollout_id == parent_as(:rollout).id and i.status == "pending"
            )
      )

    with %Rollout{} <- rollout,
         {:ok, %{base_version: base}} <- Managed.verify_upgrade(pinned_release(rollout)) do
      Repo.update_all(query, set: [base_version: base])
    end
  end

  defp dispatch_item(%{base_version: nil}, _item),
    do: Repo.rollback({:dispatch_failed, :no_upgrade_path})

  defp dispatch_item(rollout, item) do
    release = pinned_release(rollout)

    case queue_item(item, rollout, release) do
      {:ok, operation} ->
        item
        |> Ecto.Changeset.change(status: "running", operation_id: operation.id)
        |> Repo.update!()

        {:dispatch, operation}

      {:error, reason} ->
        Repo.rollback({:dispatch_failed, reason})
    end
  end

  defp pinned_release(rollout) do
    %{
      version: rollout.version,
      url: rollout.url,
      sha256: rollout.sha256,
      base_version: rollout.base_version
    }
  end

  defp queue_item(item, rollout, release) do
    Repo.transaction(fn ->
      ManagedUpdates.queue_pinned!(item.instance_id, rollout.requested_by, release)
    end)
  end

  defp pause_dispatch_failure(id, reason) do
    Repo.transaction(fn ->
      rollout = Repo.one!(from r in Rollout, where: r.id == ^id, lock: "FOR UPDATE")

      if rollout.status == "running" do
        item =
          Repo.one!(
            from i in Item,
              where: i.rollout_id == ^id and i.status == "pending",
              order_by: [asc: i.position],
              limit: 1,
              lock: "FOR UPDATE"
          )

        fail_item(rollout, item, inspect(reason))
      end
    end)

    :ok
  end

  defp reconcile_item(rollout, item) do
    operation = Repo.get!(Bastion.Nodes.Operation, item.operation_id)

    case operation.status do
      "ok" ->
        item |> Ecto.Changeset.change(status: "ok") |> Repo.update!()
        advance_locked(rollout)

      "error" ->
        fail_item(rollout, item, inspect(operation.result))

      "unknown" ->
        item |> Ecto.Changeset.change(status: "unknown") |> Repo.update!()
        pause_reason(rollout, "Результат команды неизвестен, требуется сверка с нодой")

      _ ->
        :waiting
    end
  end

  defp fail_item(rollout, item, reason) do
    item |> Ecto.Changeset.change(status: "error", error: reason) |> Repo.update!()
    pause_reason(rollout, reason)
  end

  defp pause_reason(rollout, reason) do
    rollout
    |> Ecto.Changeset.change(status: "paused", paused_reason: reason)
    |> Repo.update!()

    :paused
  end

  defp select_candidates(ids, canary_id, release) do
    with {:ok, targets} <- eligible_targets(release) do
      allowed = MapSet.new(targets, & &1.id)
      ids = if ids == [], do: Enum.map(targets, & &1.id), else: Enum.uniq(ids)

      if ids != [] and canary_id in ids and Enum.all?(ids, &MapSet.member?(allowed, &1)),
        do: {:ok, [canary_id | Enum.sort(ids -- [canary_id])]},
        else: {:error, :invalid_selection}
    end
  end
end
