defmodule Bastion.Checks.Reconcile do
  use Oban.Worker, queue: :checks, max_attempts: 1
  @impl true
  def perform(_) do
    Bastion.Fleet.reconcile()
    :ok
  end
end
