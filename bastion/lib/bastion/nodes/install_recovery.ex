defmodule Bastion.Nodes.InstallRecovery do
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @impl true
  def init(state) do
    send(self(), :recover)
    {:ok, state}
  end

  @impl true
  def handle_info(:recover, state) do
    Bastion.Nodes.SshInstaller.cleanup_stale_credentials()

    try do
      Bastion.Nodes.recover_interrupted_installs()
      Bastion.Nodes.expire_stalled_installs()
    rescue
      Postgrex.Error -> :ok
    end

    Process.send_after(self(), :check_stalled, :timer.minutes(1))
    {:noreply, state}
  end

  def handle_info(:check_stalled, state) do
    try do
      Bastion.Nodes.expire_stalled_installs()
    rescue
      Postgrex.Error -> :ok
    end

    Process.send_after(self(), :check_stalled, :timer.minutes(1))
    {:noreply, state}
  end
end
