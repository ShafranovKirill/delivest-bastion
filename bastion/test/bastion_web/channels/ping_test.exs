defmodule BastionWeb.PingTest do
  use BastionWeb.ChannelCase, async: false
  alias Bastion.{Nodes, Repo}
  alias Bastion.Checks.{Minute, Ping, Probe}

  defp session(id, key, caps) do
    {:ok, s} =
      connect(BastionWeb.NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", key}]}
      )

    {:ok, %{capabilities: ^caps}, joined} =
      subscribe_and_join(s, "node:" <> id, %{"protocol_version" => 1, "capabilities" => caps})

    joined
  end

  test "old join, delayed reply, stale telemetry and replacement session" do
    {:ok, n, t} = Nodes.create_node("ping")
    {:ok, _, key} = Nodes.register(t, 1)
    session(n.id, key, [])
    now = DateTime.add(DateTime.utc_now(), 100)
    assert Ping.run(Nodes.get_node(n.id), now)["link"] == "heartbeat_only"
    s = session(n.id, key, ["ping_v1"])
    node = Nodes.get_node(n.id)
    task = Task.async(fn -> Ping.run(node, now, 100) end)
    assert_push "ping", %{request_id: old}
    assert Task.await(task)["link"] == "timeout"
    task = Task.async(fn -> Ping.run(node, now) end)
    assert_push "ping", %{request_id: id}
    push(s, "pong", %{"request_id" => old})
    refute Task.yield(task, 20)
    push(s, "pong", %{"request_id" => id})
    assert %{"link" => "pong", "heartbeat" => "stale"} = Task.await(task)
    [c] = Minute.plan(now)
    task = Task.async(fn -> Probe.run(c.id, fn -> now end) end)
    assert_push "ping", %{request_id: previous}
    session(n.id, key, ["ping_v1"])
    push(s, "pong", %{"request_id" => previous})
    Task.await(task)
    assert Repo.get!(Minute, c.id).state == "superseded"
  end
end
