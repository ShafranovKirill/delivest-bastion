defmodule Bastion.ManagedInstances.Reservation do
  @moduledoc "Validates and reserves a managed instance before external provisioning."
  import Ecto.Query
  alias Bastion.{Domains, Nodes, Repo}
  alias Bastion.Domains.Domain
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.Operation

  @slug ~r/\A[a-z0-9](?:[a-z0-9-]{0,55}[a-z0-9])?\z/
  @short_name_rules "От 1 до 57 латинских букв, цифр или дефисов. Начало и конец — буква или цифра."

  def short_name_rules, do: @short_name_rules

  def validate_short_name(short_name) do
    short = short_name |> to_string() |> String.trim() |> String.downcase()

    cond do
      not Regex.match?(@slug, short) ->
        {:error, :invalid_short_name}

      Repo.exists?(
        from d in Domain,
          where:
            d.hostname in ^[
              "#{short}.delivest.ru",
              "api-#{short}.delivest.ru",
              "media-#{short}.delivest.ru"
            ]
      ) ->
        {:error, :short_name_taken}

      true ->
        {:ok, short}
    end
  end

  def preview(attrs) when is_map(attrs) do
    with {:ok, short} <- validate_short_name(attrs["short_name"]),
         {:ok, hosts} <- normalize_hosts(attrs, short, true) do
      {:ok,
       %{
         short_name: short,
         site_hostname: hosts.site,
         api_hostname: hosts.api,
         media_hostname: hosts.media,
         dns_mode: hosts.mode,
         zone: hosts.zone
       }}
    else
      {:error, :invalid_short_name} -> {:error, %{short_name: @short_name_rules}}
      {:error, :short_name_taken} -> {:error, %{short_name: "Короткое имя уже занято"}}
      {:error, field, message} -> {:error, %{field => message}}
    end
  end

  def preview(_), do: {:error, %{short_name: @short_name_rules}}

  def create(attrs, actor) when is_map(attrs) do
    with {:ok, attrs} <- normalize(attrs),
         nil <- existing_creation(attrs, actor),
         {:ok, release} <- Bastion.Releases.Managed.latest() do
      reserve(attrs, release, actor)
    else
      {:replay, operation} -> {:ok, operation, nil}
      {:conflict, reason} -> {:error, reason}
      other -> other
    end
  end

  def create(_, _), do: {:error, :invalid_input}

  defp normalize(attrs) do
    short = attrs["short_name"] |> to_string() |> String.trim() |> String.downcase()
    name = attrs["name"] |> to_string() |> String.trim()

    with true <- Regex.match?(@slug, short) and byte_size(name) in 1..255,
         {:ok, hosts} <- normalize_hosts(attrs, short),
         {:ok, id} <- Ecto.UUID.cast(attrs["instance_id"]),
         {:ok, node_id} <- Ecto.UUID.cast(attrs["node_id"]) do
      {:ok, Map.merge(hosts, %{id: id, node_id: node_id, short: short, name: name})}
    else
      _ -> {:error, :invalid_input}
    end
  end

  defp normalize_hosts(attrs, short, check_conflict? \\ false) do
    site = attrs["site_hostname"]

    site =
      if is_binary(site) and String.trim(site) != "",
        do: Domain.normalize(site),
        else: short <> ".delivest.ru"

    mode = if site == short <> ".delivest.ru", do: "regru", else: attrs["dns_mode"]
    zone = if mode == "regru", do: Domain.normalize(attrs["zone"] || "delivest.ru"), else: nil
    api = "api-#{short}.delivest.ru"
    media = "media-#{short}.delivest.ru"
    changeset = Domain.changeset(%Domain{}, %{hostname: site, dns_mode: mode, zone: zone})

    cond do
      mode not in ~w(regru external) ->
        {:error, :dns_mode, "Выберите поддерживаемый режим DNS"}

      not changeset.valid? ->
        {field, _} = List.first(changeset.errors)
        {:error, field, "Проверьте адрес и зону DNS"}

      site in [api, media] ->
        {:error, :site_hostname, "Адрес витрины должен отличаться от адресов API и медиа"}

      check_conflict? and Repo.exists?(from d in Domain, where: d.hostname == ^site) ->
        {:error, :site_hostname, "Адрес уже добавлен в Bastion"}

      true ->
        {:ok,
         %{
           site: site,
           mode: mode,
           zone: zone,
           api: api,
           media: media
         }}
    end
  end

  defp existing_creation(attrs, actor) do
    case Repo.get(Instance, attrs.id) do
      nil ->
        nil

      %Instance{transport: "node"} ->
        operation =
          Repo.one(
            from o in Operation,
              where: o.instance_id == ^attrs.id and o.action == "instance_create",
              order_by: [desc: o.inserted_at],
              limit: 1
          )

        key = creation_key(attrs)

        same_request? =
          Repo.exists?(
            from o in Operation,
              where:
                o.instance_id == ^attrs.id and o.action == "instance_create" and
                  o.request_key == ^key
          )

        cond do
          operation && operation.progress["stage"] == "cancelled" ->
            {:conflict, :creation_cancelled}

          operation && operation.requested_by == to_string(actor) &&
            operation.node_id == attrs.node_id && same_request? ->
            {:replay, operation}

          true ->
            {:conflict, :already_registered}
        end

      _ ->
        {:conflict, :already_registered}
    end
  end

  defp creation_key(attrs) do
    [
      attrs.id,
      attrs.node_id,
      attrs.name,
      attrs.short,
      attrs.site,
      attrs.mode,
      attrs.zone,
      attrs.api,
      attrs.media
    ]
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> then(&("create:" <> &1))
  end

  defp reserve(attrs, release, actor) do
    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [attrs.id])

      case existing_creation(attrs, actor) do
        {:replay, operation} -> Repo.rollback({:replay, operation})
        {:conflict, reason} -> Repo.rollback(reason)
        nil -> :ok
      end

      node =
        Repo.one(from n in Nodes.Node, where: n.id == ^attrs.node_id, lock: "FOR UPDATE") ||
          Repo.rollback(:node_not_found)

      if !Nodes.ready?(node) or node.maintenance, do: Repo.rollback(:node_not_ready)

      if Repo.get(Instance, attrs.id), do: Repo.rollback(:already_registered)

      if is_nil(node.public_ipv4) and is_nil(node.public_ipv6),
        do: Repo.rollback(:node_public_address_missing)

      port = free_port(node.id)
      project_name = "delivest-" <> String.replace(attrs.id, "-", "")

      hosts = %{
        "site" => attrs.site,
        "admin" => attrs.api,
        "api" => attrs.api,
        "media" => attrs.media
      }

      placement =
        case Nodes.prepare_instance(node.id, attrs.id, attrs.name, hosts, project_name, port) do
          {:ok, placement} -> placement
          {:error, reason} -> Repo.rollback(reason)
        end

      Repo.get!(Instance, attrs.id)
      |> Ecto.Changeset.change(desired_release: release.version, desired_state: "running")
      |> Repo.update!()

      {site, proof} = new_binding(attrs.site, attrs.mode, attrs.zone, attrs.id, "site", true)
      {api, _} = new_binding(attrs.api, "regru", "delivest.ru", attrs.id, "api", true)
      {media, _} = new_binding(attrs.media, "regru", "delivest.ru", attrs.id, "media", true)

      addresses = [node.public_ipv4, node.public_ipv6] |> Enum.reject(&is_nil/1)

      args = %{
        "release_url" => release.url,
        "release_sha256" => release.sha256,
        "release_version" => release.version,
        "gateway_port" => port,
        "site_hostname" => attrs.site,
        "admin_hostname" => attrs.api,
        "api_hostname" => attrs.api,
        "media_hostname" => attrs.media,
        "site_binding_id" => site.id,
        "admin_binding_id" => api.id,
        "api_binding_id" => api.id,
        "media_binding_id" => media.id,
        "expected_addresses" => addresses
      }

      operation =
        case Nodes.queue_deferred(attrs.id, "instance_create", actor, args) do
          {:ok, operation} -> operation
          {:error, reason} -> Repo.rollback(reason)
        end

      operation =
        operation
        |> Ecto.Changeset.change(
          request_key: creation_key(attrs),
          status: "waiting_external",
          progress: %{"stage" => "waiting_dns"}
        )
        |> Repo.update!()

      Bastion.ManagedInstances.ProvisionWorker.enqueue!(operation.id)
      {placement, operation, proof}
    end)
    |> case do
      {:ok, {_placement, operation, proof}} ->
        {:ok, operation, proof}

      {:error, {:replay, operation}} ->
        {:ok, operation, nil}

      error ->
        error
    end
  end

  defp free_port(node_id) do
    occupied =
      Repo.all(
        from p in Nodes.Placement,
          where: p.node_id == ^node_id and p.state != "retired",
          select: p.gateway_port
      )
      |> MapSet.new()

    Enum.find(20_000..60_000, &(not MapSet.member?(occupied, &1))) || Repo.rollback(:no_free_port)
  end

  defp new_binding(host, mode, zone, instance_id, purpose, primary) do
    domain =
      case %Domain{}
           |> Domain.changeset(%{hostname: host, dns_mode: mode, zone: zone})
           |> Repo.insert() do
        {:ok, domain} -> domain
        {:error, reason} -> Repo.rollback(reason)
      end

    case Domains.reserve_with_proof(domain.id, instance_id, purpose, primary) do
      {:ok, pair} -> pair
      {:error, reason} -> Repo.rollback(reason)
    end
  end
end
