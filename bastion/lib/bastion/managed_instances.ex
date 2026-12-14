defmodule Bastion.ManagedInstances do
  @moduledoc "Creation and domain changes for Node-managed franchises."
  import Ecto.Query

  alias Bastion.{Domains, Nodes, Repo}
  alias Bastion.Domains.{Binding, Domain}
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

  def creation_operation(instance_id, actor) do
    with {:ok, id} <- Ecto.UUID.cast(instance_id) do
      Repo.one(
        from o in Operation,
          where:
            o.instance_id == ^id and o.action == "instance_create" and
              o.requested_by == ^to_string(actor),
          order_by: [desc: o.inserted_at],
          limit: 1
      )
    else
      _ -> nil
    end
  end

  def active_creation_instance_ids do
    Repo.all(
      from o in Operation,
        where:
          o.action == "instance_create" and
            o.status in ["pending", "running", "waiting_external", "unknown"],
        select: o.instance_id
    )
    |> MapSet.new()
  end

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

      enqueue!(operation.id)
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

  def retry_create(instance_id) do
    case Repo.one(
           from o in Operation,
             where: o.instance_id == ^instance_id and o.action == "instance_create",
             order_by: [desc: o.inserted_at],
             limit: 1
         ) do
      %Operation{status: "waiting_external"} = operation ->
        Repo.transaction(fn ->
          case operation.progress["stage"] do
            stage when stage in ~w(waiting_dns dns_error) -> enqueue!(operation.id)
            "verifying" -> Bastion.Nodes.Finalization.enqueue!(operation)
            _ -> :ok
          end

          operation
        end)

      %Operation{status: status} = operation when status in ~w(pending running unknown) ->
        Nodes.dispatch_operation(operation)
        {:ok, operation}

      %Operation{status: "error", progress: %{"stage" => "cancelled"}} ->
        {:error, :creation_cancelled}

      %Operation{status: "error"} = operation ->
        Repo.transaction(fn ->
          case Nodes.queue_deferred(
                 instance_id,
                 "instance_create",
                 operation.requested_by,
                 operation.args
               ) do
            {:ok, resumed} ->
              resumed =
                resumed
                |> Ecto.Changeset.change(
                  status: "waiting_external",
                  progress: %{"stage" => "waiting_dns"}
                )
                |> Repo.update!()

              enqueue!(resumed.id)
              resumed

            {:error, reason} ->
              Repo.rollback(reason)
          end
        end)

      _ ->
        {:error, :not_retryable}
    end
  end

  def cancel_create(instance_id, actor) do
    with {:ok, id} <- Ecto.UUID.cast(instance_id),
         %Operation{id: operation_id} <-
           Repo.one(
             from(o in Operation,
               where: o.instance_id == ^id and o.action == "instance_create",
               order_by: [desc: o.inserted_at],
               limit: 1
             )
           ) do
      :global.trans({{__MODULE__, operation_id}, self()}, fn ->
        Repo.transaction(fn ->
          case Repo.one(
                 from(o in Operation,
                   where: o.id == ^operation_id and o.instance_id == ^id,
                   lock: "FOR UPDATE"
                 )
               ) do
            %Operation{status: "waiting_external", progress: %{"stage" => stage}} = operation
            when stage in ["waiting_dns", "dns_error"] ->
              operation
              |> Ecto.Changeset.change(
                status: "error",
                progress:
                  operation.progress
                  |> Map.put("stage", "cancelled")
                  |> Map.put("cancelled_by", to_string(actor)),
                result: %{"reason" => "cancelled_before_dispatch"},
                finished_at: DateTime.utc_now()
              )
              |> Repo.update!()

            _ ->
              Repo.rollback(:not_cancellable)
          end
        end)
      end)
      |> tap(fn
        {:ok, _} -> Phoenix.PubSub.broadcast(Bastion.PubSub, "managed_nodes", :nodes_updated)
        _ -> :ok
      end)
    else
      _ -> {:error, :not_cancellable}
    end
  end

  def advance_pending do
    Repo.all(
      from o in Operation.on_current_placement(),
        where:
          o.action == "instance_create" and o.status == "waiting_external" and
            fragment("?->>'stage' IN ('waiting_dns', 'dns_error')", o.progress),
        select: o.id,
        limit: 100
    )
    |> Enum.each(&advance/1)
  end

  def advance(operation_id) do
    :global.trans({{__MODULE__, operation_id}, self()}, fn -> do_advance(operation_id) end)
  end

  defp do_advance(operation_id) do
    case Repo.one(from o in Operation.on_current_placement(), where: o.id == ^operation_id) do
      %Operation{
        action: "instance_create",
        status: "waiting_external",
        progress: %{"stage" => stage}
      } = operation
      when stage in ["waiting_dns", "dns_error"] ->
        ids =
          Enum.uniq(
            Enum.map(~w(site_binding_id api_binding_id media_binding_id), &operation.args[&1])
          )

        zone_result =
          if operation.progress["zone_access_confirmed"],
            do: :ok,
            else: Domains.confirm_managed_zone_access(ids)

        operation =
          if zone_result == :ok and operation.progress["zone_access_confirmed"] != true do
            operation
            |> Ecto.Changeset.change(
              progress: Map.put(operation.progress, "zone_access_confirmed", true)
            )
            |> Repo.update!()
          else
            operation
          end

        publish_result =
          if zone_result == :ok do
            Enum.reduce_while(ids, :ok, fn id, _ ->
              case Domains.publish_dns_for_create(id) do
                :ok -> {:cont, :ok}
                error -> {:halt, error}
              end
            end)
          else
            zone_result
          end

        result =
          if publish_result == :ok do
            Enum.reduce_while(ids, :ok, fn id, _ ->
              case Domains.check_dns_for_create(id) do
                :ok -> {:cont, :ok}
                error -> {:halt, error}
              end
            end)
          else
            publish_result
          end

        case result do
          :ok ->
            operation
            |> Ecto.Changeset.change(status: "pending", progress: %{"stage" => "dns_ready"})
            |> Repo.update!()
            |> Nodes.dispatch_operation()

          {:error, :waiting_dns} ->
            record_wait(operation, "waiting_dns")
            :waiting_dns

          {:error, reason} ->
            record_wait(operation, "dns_error", reason)
            {:error, reason}
        end

      _ ->
        :ok
    end
  end

  defp record_wait(operation, stage, reason \\ nil) do
    progress =
      operation.progress |> Map.take(["zone_access_confirmed"]) |> Map.put("stage", stage)

    progress = if reason, do: Map.put(progress, "reason", inspect(reason)), else: progress
    operation |> Ecto.Changeset.change(progress: progress) |> Repo.update!()
  end

  defp enqueue!(id) do
    case %{operation_id: id} |> Bastion.ManagedInstances.ProvisionWorker.new() |> Oban.insert() do
      {:ok, _job} -> :ok
      {:error, _reason} -> Repo.rollback(:provisioning_enqueue_failed)
    end
  end

  def bindings(instance_id), do: Domains.bindings_for(instance_id)

  def request_cleanup(instance_id, actor) do
    with %Operation{status: "error"} = creation <-
           Repo.one(
             from o in Operation,
               where: o.instance_id == ^instance_id and o.action == "instance_create",
               order_by: [desc: o.inserted_at],
               limit: 1
           ),
         true <- creation.progress["stage"] != "cancelled",
         {:ok, operation} <-
           Nodes.queue(instance_id, "instance_cleanup", actor, %{
             "confirm_instance_id" => instance_id,
             "remove_data" => false
           }) do
      {:ok, operation}
    else
      _ -> {:error, :cleanup_requires_failed_installation}
    end
  end

  def confirm_browser(binding_id, actor) do
    with %Binding{purpose: "site", state: "connected", primary: false} = binding <-
           get_binding(binding_id),
         %Operation{status: "ok", action: "domain_prepare"} = prepare <-
           Repo.get(Operation, binding.observed_records["prepare_operation_id"]),
         true <-
           prepare.instance_id == binding.instance_id and prepare.args["binding_id"] == binding.id,
         {:ok, addresses} <- Domains.expected_addresses(binding.instance_id),
         {:ok, observation} <-
           Domains.HttpsProbe.check(binding.domain.hostname, binding.id, addresses, "site") do
      verification = %{
        "id" => Ecto.UUID.generate(),
        "prepare_operation_id" => prepare.id,
        "placement_revision" => prepare.placement_revision,
        "actor" => to_string(actor),
        "checked_url" => "https://" <> binding.domain.hostname <> "/",
        "checked_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "https" => observation,
        "browser_confirmed" => true
      }

      binding
      |> Ecto.Changeset.change(
        observed_records: Map.put(binding.observed_records, "browser_verification", verification)
      )
      |> Repo.update()
    else
      _ -> {:error, :not_prepared}
    end
  end

  def activate(binding_id, actor) do
    with %Binding{purpose: "site", state: "connected", primary: false} = binding <-
           get_binding(binding_id),
         %Binding{} = previous <-
           Repo.one(
             from b in Binding,
               where:
                 b.instance_id == ^binding.instance_id and b.purpose == "site" and b.primary and
                   b.state == "connected",
               preload: :domain
           ),
         %{
           "id" => verification_id,
           "prepare_operation_id" => prepare_id,
           "placement_revision" => revision
         } <-
           binding.observed_records["browser_verification"],
         %Operation{status: "ok", action: "domain_prepare", placement_revision: ^revision} <-
           Repo.get(Operation, prepare_id),
         %{revision: ^revision} <- Nodes.placement_for(binding.instance_id),
         false <- rollback_failed?(binding.instance_id),
         {:ok, operation} <-
           Nodes.queue_deferred(binding.instance_id, "domain_activate", actor, %{
             "hostname" => binding.domain.hostname,
             "binding_id" => binding.id,
             "purpose" => "site",
             "previous_hostname" => previous.domain.hostname,
             "previous_binding_id" => previous.id,
             "verification_id" => verification_id
           }) do
      Nodes.dispatch_operation(operation)
      {:ok, operation}
    else
      _ -> {:error, :not_verified}
    end
  end

  defp rollback_failed?(instance_id) do
    match?(%Operation{status: "error"}, latest_rollback(instance_id))
  end

  def retry_rollback(instance_id, actor) do
    case latest_rollback(instance_id) do
      %Operation{status: "error"} = failed ->
        case Nodes.queue_deferred(instance_id, "domain_rollback", actor, failed.args) do
          {:ok, retry} ->
            Nodes.dispatch_operation(retry)
            {:ok, retry}

          error ->
            error
        end

      %Operation{status: "unknown"} = uncertain ->
        Nodes.dispatch_operation(uncertain)
        {:ok, uncertain}

      _ ->
        {:error, :not_retryable}
    end
  end

  defp latest_rollback(instance_id) do
    Repo.one(
      from o in Operation,
        where: o.instance_id == ^instance_id and o.action == "domain_rollback",
        order_by: [desc: o.inserted_at, desc: o.id],
        limit: 1
    )
  end

  defp get_binding(id) do
    case Repo.get(Binding, id) do
      nil -> nil
      binding -> Repo.preload(binding, :domain)
    end
  end
end
