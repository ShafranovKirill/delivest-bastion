defmodule Bastion.ManagedInstances do
  @moduledoc "Creation and domain changes for Node-managed franchises."
  import Ecto.Query

  alias Bastion.{Domains, Nodes, Repo}
  alias Bastion.Domains.Binding
  alias Bastion.Nodes.Operation

  defdelegate short_name_rules(), to: Bastion.ManagedInstances.Reservation
  defdelegate validate_short_name(short_name), to: Bastion.ManagedInstances.Reservation
  defdelegate preview(attrs), to: Bastion.ManagedInstances.Reservation
  defdelegate create(attrs, actor), to: Bastion.ManagedInstances.Reservation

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
            stage when stage in ~w(waiting_dns dns_error) ->
              Bastion.ManagedInstances.ProvisionWorker.enqueue!(operation.id)

            "verifying" ->
              Bastion.Nodes.Finalization.enqueue!(operation)

            _ ->
              :ok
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

              Bastion.ManagedInstances.ProvisionWorker.enqueue!(resumed.id)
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
      Bastion.ManagedInstances.OperationLock.with_lock(operation_id, fn ->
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

  defdelegate advance_pending(), to: Bastion.ManagedInstances.DnsGate
  defdelegate advance(operation_id), to: Bastion.ManagedInstances.DnsGate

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
