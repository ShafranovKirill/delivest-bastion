defmodule Bastion.ManagedInstances.DnsGate do
  @moduledoc "Reconciles DNS after the durable creation reservation commits."
  import Ecto.Query
  alias Bastion.{Domains, Nodes, Repo}
  alias Bastion.Nodes.Operation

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
    Bastion.ManagedInstances.OperationLock.with_lock(operation_id, fn ->
      do_advance(operation_id)
    end)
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
end
