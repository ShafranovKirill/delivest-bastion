defmodule Bastion.Domains.FinalizeWorker do
  use Oban.Worker,
    queue: :provisioning,
    max_attempts: 5,
    unique: [period: :infinity, states: :incomplete, keys: [:operation_id]]

  alias Bastion.{Domains, Nodes, Repo}
  alias Bastion.Nodes.Operation

  @impl true
  def perform(%Oban.Job{args: %{"operation_id" => id}}) do
    with %Operation{action: action, status: status} = operation <- Repo.get(Operation, id),
         true <- action in ~w(domain_prepare domain_release) and status in ~w(ok error),
         true <- Nodes.deliverable?(operation) do
      case Domains.complete_operation(operation) do
        {:error, reason} when reason in [:https_unverified, :release_unconfirmed] ->
          failed =
            operation
            |> Ecto.Changeset.change(
              status: "error",
              result: Map.put(operation.result, "reason", to_string(reason)),
              finished_at: DateTime.utc_now()
            )
            |> Repo.update!()

          Domains.complete_operation(failed)
          :ok

        {:error, reason} ->
          {:error, reason}

        _ ->
          :ok
      end
    else
      _ -> :ok
    end
  end
end
