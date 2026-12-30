defmodule Bastion.ManagedInstances.ProvisionWorker do
  use Oban.Worker,
    queue: :provisioning,
    max_attempts: 1,
    unique: [period: :infinity, states: :incomplete, keys: [:operation_id]]

  def enqueue!(id) do
    case %{operation_id: id} |> new() |> Oban.insert() do
      {:ok, _job} -> :ok
      {:error, _reason} -> Bastion.Repo.rollback(:provisioning_enqueue_failed)
    end
  end

  @impl true
  def perform(%Oban.Job{args: %{"operation_id" => id}}) do
    case Bastion.ManagedInstances.advance(id) do
      {:error, _} -> :ok
      _ -> :ok
    end
  end
end
