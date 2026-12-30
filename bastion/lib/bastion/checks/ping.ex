defmodule Bastion.Checks.Ping do
  import Ecto.Query
  alias Bastion.{Nodes.Node, Repo}

  def attach(id, revision, supported) do
    session = Ecto.UUID.generate()
    :yes = :global.register_name({__MODULE__, session}, self())

    {1, _} =
      Repo.update_all(
        from(n in Node,
          where:
            n.id == ^id and n.credential_revision == ^revision and is_nil(n.credential_revoked_at)
        ),
        set: [probe_session: session, ping_supported: supported]
      )

    session
  end

  def run(node, now, timeout \\ 10_000) do
    age =
      DateTime.diff(
        now,
        node.last_seen_at || node.registered_at || node.inserted_at,
        :millisecond
      )

    heartbeat =
      cond do
        age >= 90_000 or age < -30_000 -> "stale"
        is_nil(node.last_seen_at) -> "starting"
        true -> "fresh"
      end

    pid = :global.whereis_name({__MODULE__, node.probe_session})

    link =
      cond do
        node.credential_revoked_at -> "revoked"
        is_nil(node.credential_hash) -> "registration"
        pid == :undefined -> "disconnected"
        not node.ping_supported -> "heartbeat_only"
        true -> request(pid, timeout)
      end

    %{
      "link" => link,
      "heartbeat" => heartbeat,
      "last_seen_at" => node.last_seen_at && DateTime.to_iso8601(node.last_seen_at),
      "mode" => if(node.ping_supported, do: "ping", else: "heartbeat_only"),
      "maintenance" => node.maintenance,
      "session" => node.probe_session
    }
  end

  defp request(pid, timeout) do
    ref = Process.monitor(pid)
    id = Ecto.UUID.generate()
    deadline = System.monotonic_time(:millisecond) + timeout
    send(pid, {:probe, self(), id})

    try do
      receive do
        {:pong, ^pid, ^id} ->
          if System.monotonic_time(:millisecond) <= deadline, do: "pong", else: "timeout"

        {:DOWN, ^ref, :process, _, _} ->
          "disconnected"
      after
        timeout -> "timeout"
      end
    after
      Process.demonitor(ref, [:flush])
    end
  end
end
