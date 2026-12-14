defmodule Bastion.Nodes.Finalization do
  @moduledoc false

  import Ecto.Query
  require Logger

  alias Bastion.Domains.Binding
  alias Bastion.Nodes.Operation
  alias Bastion.Repo

  @managed Bastion.ManagedInstances.FinalizeWorker
  @domain Bastion.Domains.FinalizeWorker
  @managed_actions ~w(instance_create domain_activate domain_rollback)
  @domain_actions ~w(domain_prepare domain_release)

  def enqueue!(%Operation{id: id, action: action, status: status, progress: progress}) do
    worker =
      cond do
        action in @managed_actions and status == "waiting_external" and
            progress["stage"] == "verifying" ->
          @managed

        action in @domain_actions and status in ~w(ok error) ->
          @domain

        true ->
          nil
      end

    if worker do
      case enqueue(worker, id) do
        {:ok, _job} -> :ok
        {:error, _reason} -> Repo.rollback(:finalization_enqueue_failed)
      end
    else
      :ok
    end
  end

  def recover_pending do
    # Legacy default jobs remain disabled. Rebuild work from current placements and bindings.
    managed =
      from o in Operation.on_current_placement(),
        where:
          o.action in ^@managed_actions and o.status == "waiting_external" and
            fragment("?->>'stage' = 'verifying'", o.progress)

    domains =
      from o in Operation.on_current_placement(),
        join: b in Binding,
        on:
          b.active_operation_id == o.id and b.instance_id == o.instance_id and
            fragment("?::text = ?->>'binding_id'", b.id, o.args),
        where:
          o.action in ^@domain_actions and o.status in ["ok", "error"] and b.state != "released"

    recover(managed, @managed)
    recover(domains, @domain)
  end

  defp recover(operations, worker) do
    name = Oban.Worker.to_string(worker)

    Repo.all(
      from o in operations,
        where:
          not exists(
            from job in Oban.Job,
              where:
                job.queue == "provisioning" and job.worker == ^name and
                  job.state in ["available", "scheduled", "executing", "retryable"] and
                  fragment("?->>'operation_id' = ?::text", job.args, parent_as(:operation).id)
          ),
        select: o.id,
        order_by: [asc: o.updated_at, asc: o.id],
        limit: 100
    )
    |> Enum.each(fn id ->
      case enqueue(worker, id) do
        {:ok, _job} ->
          :ok

        {:error, _reason} ->
          Logger.warning("Could not enqueue Node finalization for operation #{id}")
      end
    end)
  end

  defp enqueue(worker, id), do: %{operation_id: id} |> worker.new() |> Oban.insert()
end
