defmodule Bastion.MinuteTest do
  use Bastion.DataCase, async: false
  alias Bastion.{Inventory, Nodes}
  alias Bastion.Checks.{Minute, Probe, External, Ping}

  defp app(conn) do
    if conn.request_path == "/ready",
      do: Req.Test.json(conn, %{"status" => "ok"}),
      else: Plug.Conn.send_resp(conn, 200, ~s(<div id="app"></div>))
  end

  test "Oban cron fanout, manual drains and retention" do
    Inventory.fleet()
    Req.Test.stub(Bastion.Http, &app/1)
    assert :ok = Bastion.Checks.Worker.perform(%Oban.Job{})
    assert [[nil]] = Repo.query!(File.read!("priv/monitoring/freshness.sql")).rows
    assert %{success: 2, failure: 0} = Oban.drain_queue(queue: :node_checks)
    assert %{success: 4, failure: 0} = Oban.drain_queue(queue: :public_checks)
    [first | _] = Repo.all(Minute)
    sql = File.read!("priv/monitoring/freshness.sql")
    assert [[timestamp]] = Repo.query!(sql).rows
    assert DateTime.compare(timestamp, first.minute) == :eq
    cutoff = DateTime.add(first.minute, -30, :day)
    Repo.insert!(%Minute{first | id: nil, minute: DateTime.add(cutoff, -60)})
    Minute.plan(DateTime.add(first.minute, 60))
    assert Repo.aggregate(Minute, :count) == 12
  end

  test "sixty UTC minutes, one job and one result per target including empty node" do
    Inventory.fleet()
    {:ok, _, token} = Nodes.create_node("empty")
    {:ok, _, _} = Nodes.register(token, 1)
    Req.Test.stub(Bastion.Http, &app/1)
    base = Minute.floor_time(DateTime.utc_now())

    times =
      for m <- 0..59 do
        start = System.monotonic_time(:millisecond)

        clock = fn ->
          DateTime.add(
            base,
            m * 60_000 + System.monotonic_time(:millisecond) - start,
            :millisecond
          )
        end

        checks = Minute.plan(clock.())
        assert length(checks) == 7
        assert [] == Minute.plan(clock.())

        checks
        |> Task.async_stream(fn c -> Probe.run(c.id, clock) end, max_concurrency: 7)
        |> Enum.each(fn {:ok, :ok} -> :ok end)

        assert :ok = Probe.run(hd(checks).id, clock)
        System.monotonic_time(:millisecond) - start
      end

    rows = Repo.all(Minute)
    assert length(rows) == 420
    assert Enum.all?(Enum.frequencies_by(rows, & &1.target_id), fn {_, n} -> n == 60 end)

    assert Enum.all?(rows, fn c ->
             c.state == "complete" and DateTime.diff(c.started_at, c.minute) < 10 and
               DateTime.diff(c.finished_at, c.minute) < 60
           end)

    assert Repo.aggregate(from(j in Oban.Job, where: j.queue == "public_checks"), :count) == 240
    assert Repo.aggregate(from(j in Oban.Job, where: j.queue == "node_checks"), :count) == 180

    IO.inspect(
      {Enum.max(times), Repo.query!("SELECT avg(pg_column_size(t)) FROM minute_checks t").rows},
      label: "max cycle ms, mean heap bytes"
    )
  end

  test "blocked site cannot hold API or node, lost job and absent cron are coverage gaps" do
    {[node | _], [north | _], _} = Inventory.fleet()
    now = DateTime.utc_now()
    checks = Minute.plan(now)
    slow = Enum.find(checks, &(&1.target_id == north.id))
    fast = Enum.find(checks, &(&1.target_id == node.id))
    owner = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(owner, {conn.request_path, self()})

      if conn.request_path == "/",
        do:
          (receive do
             :release -> :ok
           end)

      app(conn)
    end)

    task = Task.async(fn -> Probe.run(slow.id, fn -> now end) end)
    assert_receive {"/", pid}
    assert_receive {"/ready", _}
    assert :ok = Probe.run(fast.id, fn -> now end)
    assert Repo.get!(Minute, fast.id).facts["link"] == "disconnected"
    assert Repo.get!(Minute, slow.id).state == "running"
    placement = Nodes.placement_for(north.id)
    Repo.update!(Ecto.Changeset.change(placement, revision: placement.revision + 1))
    send(pid, :release)
    Task.await(task)
    assert Repo.get!(Minute, slow.id).state == "superseded"
    refute Bastion.Instances.get_instance(north.id).checked_at
    Minute.plan(DateTime.add(now, 120))
    assert Repo.aggregate(from(c in Minute, where: c.state == "missed"), :count) == 4
    assert Repo.aggregate(from(c in "check_cycles", where: c.state == "missed"), :count) == 1
  end

  @tag capture_log: true
  test "crashing task does not become an outage or prevent other checks" do
    {_, [north, center | _], _} = Inventory.fleet()
    now = DateTime.utc_now()
    checks = Minute.plan(now)

    Req.Test.stub(Bastion.Http, fn conn ->
      if conn.host == "north.test", do: exit(:boom), else: app(conn)
    end)

    run = fn i -> Probe.run(Enum.find(checks, &(&1.target_id == i.id)).id, fn -> now end) end
    assert_raise RuntimeError, fn -> run.(north) end
    assert :ok = run.(center)
    assert Repo.get_by!(Minute, target_id: north.id).state == "worker_error"
    assert Repo.get_by!(Minute, target_id: center.id).state == "complete"
  end

  test "transport facts are bounded and redacted" do
    assert External.run(%{})["site"]["reason"] == "unconfigured"

    Req.Test.stub(Bastion.Http, fn conn ->
      Process.sleep(500)
      app(conn)
    end)

    assert External.run(%{"api" => "api.test"}, 20)["api"]["reason"] == "timeout"
    Req.Test.stub(Bastion.Http, fn conn -> Req.Test.transport_error(conn, :nxdomain) end)
    assert External.check("dns.test")["reason"] == "dns"

    Req.Test.stub(Bastion.Http, fn conn ->
      Req.Test.transport_error(conn, {:tls_alert, {:unknown_ca, ~c"secret"}})
    end)

    tls = External.check("tls.test")
    assert tls["reason"] == "tls"
    refute inspect(tls) =~ "secret"
  end

  test "registration grace starts on registration, revocation is distinct" do
    {:ok, node, token} = Nodes.create_node("old")
    assert Ping.run(node, DateTime.utc_now())["link"] == "registration"
    {:ok, node, _} = Nodes.register(token, 1)
    assert Ping.run(node, DateTime.add(node.registered_at, 89))["heartbeat"] == "starting"
    assert Ping.run(node, DateTime.add(node.registered_at, 90))["heartbeat"] == "stale"

    assert Ping.run(%{node | credential_revoked_at: DateTime.utc_now()}, DateTime.utc_now())[
             "link"
           ] == "revoked"
  end
end
