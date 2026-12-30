defmodule Bastion.Nodes.Transition do
  alias Bastion.Repo
  @unresolved ~w(pending running waiting_external unknown)

  def transition(operation, "command_ack", _payload) do
    if operation.status in ~w(pending running unknown) do
      operation
      |> Ecto.Changeset.change(
        status: "running",
        acknowledged_at: DateTime.utc_now(),
        started_at: operation.started_at || DateTime.utc_now()
      )
      |> Repo.update!()
    else
      operation
    end
  end

  def transition(operation, "command_progress", %{"progress" => progress})
      when is_map(progress) do
    if operation.status in @unresolved and operation.progress["stage"] != "verifying" do
      status = if progress["waiting_external"] == true, do: "waiting_external", else: "running"

      operation
      |> Ecto.Changeset.change(
        status: status,
        progress: progress,
        started_at: operation.started_at || DateTime.utc_now()
      )
      |> Repo.update!()
    else
      operation
    end
  end

  def transition(operation, "command_result", %{"status" => status} = payload)
      when status in ~w(ok error unknown) do
    if operation.status == "waiting_external" and operation.progress["stage"] == "verifying" do
      operation
    else
      transition_result(operation, status, payload)
    end
  end

  def transition(_operation, _, _), do: Repo.rollback(:invalid_transition)

  defp transition_result(operation, status, payload) do
    if operation.status in @unresolved do
      finished_at = if status == "unknown", do: nil, else: DateTime.utc_now()
      result = if is_map(payload["result"]), do: payload["result"], else: %{}

      verifying =
        status == "ok" and
          operation.action in ~w(instance_create domain_activate domain_rollback)

      operation
      |> Ecto.Changeset.change(
        status: if(verifying, do: "waiting_external", else: status),
        result: result,
        progress:
          if(verifying,
            do: Map.put(operation.progress, "stage", "verifying"),
            else: operation.progress
          ),
        finished_at: if(verifying, do: nil, else: finished_at)
      )
      |> Repo.update!()
    else
      operation
    end
  end
end
