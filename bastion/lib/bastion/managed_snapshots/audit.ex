defmodule Bastion.ManagedSnapshots.Audit do
  @moduledoc "Read-only inventory. Capacity input is measured free bytes by profile, never inferred from S3."
  import Ecto.Query
  alias Bastion.{ManagedSnapshots, Nodes, Repo}
  alias Bastion.Nodes.Operation
  alias Bastion.Snapshots.Snapshot

  def report(free_bytes \\ %{}) do
    copies =
      Repo.all(
        from s in Snapshot,
          where: s.kind == "full" and s.status == "ok" and not is_nil(s.node_operation_id),
          order_by: [desc: s.finished_at, desc: s.inserted_at, desc: s.id]
      )

    latest = Enum.uniq_by(copies, & &1.instance_id)

    jobs =
      Repo.all(
        from j in Oban.Job, where: j.queue == "default" and like(j.worker, "%FinalizeWorker")
      )

    %{
      legacy:
        for(
          s <- copies,
          is_nil(s.storage_profile_id),
          do:
            Map.merge(identity(s), %{held: ManagedSnapshots.held?(s), finished_at: s.finished_at})
        ),
      latest:
        Enum.map(latest, fn s ->
          Map.merge(identity(s), %{
            availability: ManagedSnapshots.availability(s),
            size: s.size,
            drill_at: s.drill_at,
            drill_status: s.drill_status
          })
        end),
      capacity:
        latest
        |> Enum.group_by(& &1.storage_profile_id)
        |> Enum.map(fn {id, group} ->
          free = free_bytes[id]

          required =
            if Enum.all?(group, &is_integer(&1.size)), do: Enum.sum(Enum.map(group, & &1.size))

          state =
            cond do
              is_nil(id) or not is_integer(free) or is_nil(required) -> :unknown
              free <= required -> :low
              true -> :above_last_batch
            end

          %{profile_id: id, free_bytes: free, last_batch_bytes: required, state: state}
        end),
      jobs: Enum.map(jobs, &review/1)
    }
  end

  defp identity(s),
    do: %{snapshot_id: s.id, instance_id: s.instance_id, profile_id: s.storage_profile_id}

  defp review(job) do
    id =
      case Ecto.UUID.cast(job.args["operation_id"]) do
        {:ok, id} -> id
        _ -> nil
      end

    op = id && Repo.get(Operation, id)

    owner =
      case job.worker do
        "Bastion.Domains.FinalizeWorker" -> :domains
        "Bastion.ManagedInstances.FinalizeWorker" -> :instances
        _ -> :unknown
      end

    duplicate =
      id &&
        Repo.exists?(
          from j in Oban.Job,
            where:
              j.id != ^job.id and like(j.worker, "%FinalizeWorker") and
                fragment("?->>'operation_id' = ?", j.args, ^id)
        )

    decision =
      cond do
        job.state != "available" ->
          :inspect_state

        is_nil(id) ->
          :invalid_reference

        is_nil(op) ->
          :orphan

        duplicate ->
          :check_duplicate

        not Nodes.deliverable?(op) ->
          :stale_placement

        owner == :instances and op.action in ~w(instance_create domain_activate domain_rollback) and
          op.status == "waiting_external" and op.progress["stage"] == "verifying" ->
          :verify_effects

        owner == :domains and op.action in ~w(domain_prepare domain_release) and
            op.status in ~w(ok error) ->
          :verify_binding

        true ->
          :owner_or_state_mismatch
      end

    %{
      job_id: job.id,
      owner: owner,
      queue: job.queue,
      target_queue: if(owner != :unknown, do: "provisioning"),
      state: job.state,
      operation_id: id,
      instance_id: op && op.instance_id,
      operation_status: op && op.status,
      duplicate: duplicate,
      decision: decision
    }
  end
end
