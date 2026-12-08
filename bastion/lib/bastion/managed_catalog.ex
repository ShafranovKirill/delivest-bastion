defmodule Bastion.ManagedCatalog do
  @moduledoc """
  The latest published stable release of the managed catalog, shared by the pages so they
  tell the same story and one page view never waits on GitHub.

  The first read asks GitHub in the background; until an answer arrives the callers get
  `{:error, :unavailable}` and show the release as not checked. A `nil` config value or a
  request failure is retried after `retry_ms` (60 seconds by default).
  """

  use GenServer

  alias Bastion.Releases.Managed

  @name __MODULE__

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: @name)

  @doc "The cached release `{:ok, %{version: version}}` or `{:error, :unavailable}`."
  def latest, do: GenServer.call(@name, :latest)

  @doc false
  def put(result), do: GenServer.call(@name, {:put, result})

  @impl true
  def init(_opts) do
    if Application.get_env(:bastion, :managed_catalog_fetch, true), do: send(self(), :refresh)
    {:ok, %{value: nil, at: nil, started: nil}}
  end

  @impl true
  def handle_call(:latest, _from, state) do
    {_, state} = refresh_if_stale(state)
    {:reply, value(state), state}
  end

  def handle_call({:put, result}, _from, state) do
    {:reply, :ok, %{state | value: result, at: System.monotonic_time(:millisecond), started: nil}}
  end

  @impl true
  def handle_info(:refresh, state) do
    {_, state} = refresh_if_stale(state)
    {:noreply, state}
  end

  def handle_info({ref, result}, %{started: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{started: %Task{ref: ref}} = state) do
    {:noreply, finish(state, {:error, :unavailable})}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp refresh_if_stale(state) do
    now = System.monotonic_time(:millisecond)

    if Application.get_env(:bastion, :managed_catalog_fetch, true) and is_nil(state.started) and
         stale?(state, now) do
      task = Task.Supervisor.async_nolink(Bastion.TaskSupervisor, fn -> Managed.catalog() end)
      {:started, %{state | started: task, at: now}}
    else
      {:unchanged, state}
    end
  end

  defp finish(state, result) do
    %{state | value: result, started: nil, at: System.monotonic_time(:millisecond)}
  end

  defp value(%{value: nil}), do: {:error, :unavailable}
  defp value(%{value: value}), do: value

  defp stale?(%{at: nil}, _now), do: true

  defp stale?(%{at: at, value: value}, now) do
    retry = Application.get_env(:bastion, :managed_catalog_retry_ms, 60_000)
    ok_cached? = match?({:ok, _}, value)
    age = now - at
    (ok_cached? and age > max(retry, 300_000)) or (not ok_cached? and age > retry)
  end
end
