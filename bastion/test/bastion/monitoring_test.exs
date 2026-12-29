defmodule Bastion.MonitoringTest do
  use BastionWeb.ConnCase, async: false
  alias Bastion.Repo
  import Phoenix.LiveViewTest
  alias Bastion.{Inventory, Monitoring, Maintenance}
  alias Bastion.Checks.Minute
  alias Bastion.Monitoring.{Event, Delivery, Incident, Outbox}
  import Ecto.Query

  setup do
    for {k, v} <- [
          fleet: [notify: true],
          telegram_bot_token: "mock",
          telegram_chat_id: "41",
          incident_chats: ["41", "42"]
        ] do
      old = Application.fetch_env(:bastion, k)
      Application.put_env(:bastion, k, v)

      on_exit(fn ->
        case old do
          {:ok, val} -> Application.put_env(:bastion, k, val)
          :error -> Application.delete_env(:bastion, k)
        end
      end)
    end

    {[n, m], [a, b, c], agent} = Inventory.fleet()
    %{n: n, m: m, a: a, b: b, c: c, agent: agent}
  end

  defp time(min), do: DateTime.add(~U[2026-12-29 12:00:01.000000Z], 60 * min)

  defp check(target, min, result) do
    at = time(min)
    node = match?(%Bastion.Nodes.Node{}, target)
    p = if !node, do: Bastion.Nodes.placement_for(target.id)

    facts =
      if node do
        %{
          "link" => if(result == :stale, do: "pong", else: result),
          "heartbeat" => if(result == :stale, do: "stale", else: "fresh"),
          "mode" => "ping"
        }
      else
        %{
          "external" =>
            Map.new(~w(site api), fn k ->
              {k, if(result == k, do: %{"ok" => false, "status" => 503}, else: %{"ok" => true})}
            end)
        }
      end

    Repo.transaction(fn ->
      row =
        Repo.insert!(%Minute{
          kind: if(node, do: "node", else: "instance"),
          target_id: target.id,
          node_id: if(node, do: target.id, else: p && p.node_id),
          revision: if(node, do: target.credential_revision, else: (p && p.revision) || 0),
          state: if(result in ~w(missed worker_error superseded), do: result, else: "complete"),
          minute: Minute.floor_time(at),
          finished_at: at,
          facts: facts
        })

      Monitoring.record(row)
    end)
  end

  defp events, do: Repo.all(from e in Event, order_by: e.id)

  defp rows(e),
    do: Repo.all(from d in Delivery, where: d.event_id == ^e.id, order_by: d.recipient)

  test "one site, five failures, one threaded recovery and separate recipients", %{
    a: a,
    b: b,
    n: n
  } do
    for min <- 0..5 do
      check(n, min, "pong")
      check(b, min, "ok")
      check(a, min, if(min == 5, do: "ok", else: "api"))
    end

    assert [open, closed] = events()
    assert open.text =~ "API — HTTP 503"
    assert open.text =~ "Нода N1 отвечает"
    assert closed.text =~ "300 с"
    [first, other] = rows(open)
    [recovery, _] = rows(closed)
    at = DateTime.add(open.at, 12)
    assert {:snooze, 10} = Outbox.run(recovery.id, DateTime.add(at, 300))
    assert :ok = Outbox.run(first.id, at, fn "41", _, nil -> {:ok, 78} end)
    assert :ok = Outbox.run(first.id, at)

    assert :ok =
             Outbox.run(other.id, at, fn "42", _, nil -> {:error, {:telegram_rejected, 403}} end)

    assert :ok = Outbox.run(recovery.id, DateTime.add(at, 300), fn "41", _, 78 -> {:ok, 79} end)
    assert Repo.get!(Delivery, recovery.id).status == "sent"
    assert Repo.get!(Delivery, first.id).first_attempt_at == at
    assert Repo.get!(Delivery, other.id).status == "failed"
    assert {:ok, _} = Outbox.retry(other.id, open.incident_id)
    assert {:error, :not_allowed} = Outbox.retry(other.id, open.incident_id)
  end

  test "channel alone, combined, management restored, changed reason, group, stale metrics", %{
    n: n,
    a: a,
    b: b
  } do
    for {min, link, x, y} <- [
          {0, "timeout", "ok", "ok"},
          {1, "timeout", "site", "ok"},
          {2, "pong", "site", "ok"},
          {3, "pong", "api", "ok"},
          {4, "pong", "api", "site"},
          {5, :stale, "api", "site"}
        ] do
      check(n, min, link)
      check(a, min, x)
      check(b, min, y)
    end

    assert [one, two, three, four, five, six] = events()
    assert one.text =~ "Нет связи с нодой"
    assert one.text =~ "отвечают: 2"
    assert two.text =~ "north"
    assert two.text =~ "Нет связи"
    assert three.text =~ "Управление восстановлено"
    assert three.text =~ "Витрина — HTTP 503"
    assert four.text =~ "API — HTTP 503"
    assert five.text =~ "Групповой сбой сервисов"
    assert five.incident_id == one.incident_id
    assert six.text =~ "Нет свежих метрик"
    assert six.incident_id != one.incident_id
    assert two.facts["sites"][a.id]["since"] == three.facts["sites"][a.id]["since"]

    for event <- events(), row <- rows(event) do
      assert :ok =
               Outbox.run(row.id, DateTime.add(event.at, 12), fn _, body, reply ->
                 assert body == event.text
                 assert body =~ "/monitoring/incidents/#{event.incident_id}"
                 if event.version > 1, do: assert(reply == one.id)
                 {:ok, event.id}
               end)

      assert Repo.get!(Delivery, row.id).status == "sent"
    end
  end

  test "independent nodes and agent, missing, superseded and worker error preserve outage", %{
    a: a,
    c: c,
    agent: agent
  } do
    for i <- [a, c, agent], do: check(i, 0, "site")
    assert length(events()) == 3
    check(a, 1, "missed")
    check(a, 2, "superseded")
    check(a, 3, "worker_error")
    assert Repo.aggregate(from(i in Incident, where: is_nil(i.ended_at)), :count) == 4
    check(a, 4, "ok")
    assert Repo.aggregate(from(i in Incident, where: is_nil(i.ended_at)), :count) == 2

    for e <- events() do
      for d <- rows(e), do: Outbox.run(d.id, DateTime.add(e.at, 15), fn _, _, _ -> {:ok, 9} end)
    end

    assert Enum.all?(Repo.all(Delivery), &(&1.status == "sent"))
  end

  test "maintenance isolates only one franchise and schedules exit", %{a: a, b: b} do
    {:ok, maintained} = Maintenance.start(a, 15, DateTime.truncate(time(0), :second))
    check(a, 1, "site")
    check(b, 1, "api")
    assert [e] = events()
    assert Map.keys(e.facts["issues"]) == [b.id]
    assert Repo.exists?(from j in Oban.Job, where: j.args["target"] == ^a.id)
    Maintenance.finish(maintained, DateTime.truncate(time(2), :second))
    check(a, 3, "site")
    assert [_, event] = events()
    assert event.text =~ "Групповой"
  end

  test "restart after claim, timeout, 429, backoff and protected detail", %{
    agent: agent,
    conn: conn
  } do
    check(agent, 0, "api")
    [event] = events()
    [row, _] = rows(event)
    assert catch_exit(Outbox.run(row.id, time(0), fn _, _, _ -> exit(:restart) end)) == :restart
    Outbox.recover(time(1))
    Outbox.run(row.id, time(1), fn _, _, _ -> :unknown end)
    assert %{attempts: 2, status: "retry", first_attempt_at: first} = Repo.get!(Delivery, row.id)
    assert first == time(0)

    Req.Test.stub(Bastion.Http, fn conn ->
      conn
      |> Plug.Conn.put_status(429)
      |> Req.Test.json(%{"ok" => false, "parameters" => %{"retry_after" => 77}})
    end)

    Outbox.run(row.id, time(2))
    assert Repo.get!(Delivery, row.id).next_at == DateTime.add(time(2), 77)
    assert {:snooze, 17} = Outbox.run(row.id, time(3))
    path = "/monitoring/incidents/#{event.incident_id}"
    assert {:error, {:redirect, _}} = live(conn, path)
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), path)
    assert html =~ "HTTP 429"
    refute html =~ "mock"
    Outbox.run(row.id, time(4), fn _, _, _ -> {:ok, 777} end)
    assert Repo.get!(Delivery, row.id).message_id == 777
  end

  test "new failure during management recovery is one change in either order", %{
    n: n,
    a: a,
    m: m,
    c: c
  } do
    for node <- [n, m], do: check(node, 0, "timeout")
    check(n, 1, "pong")
    check(a, 1, "api")
    check(c, 1, "api")
    check(m, 1, "pong")
    assert [_, _, left, right] = events()

    for event <- [left, right] do
      assert event.kind == "changed"
      assert event.text =~ "Управление восстановлено"
      assert event.text =~ "HTTP 503"
      refute Repo.get!(Incident, event.incident_id).ended_at
    end
  end

  test "configuration and incident rollback leave no secret or partial delivery", %{conn: conn} do
    assert {:error, :stop} =
             Repo.transaction(fn ->
               Monitoring.warning("scheduler", "Bastion", "Пропуск", time(0))
               Repo.rollback(:stop)
             end)

    assert events() == []
    assert Repo.all(Delivery) == []
    assert Repo.all(Oban.Job) |> Enum.all?(&(&1.queue != "incident_delivery"))
    Application.put_env(:bastion, :fleet, notify: false)
    {:ok, _, page} = live(init_test_session(conn, %{"admin" => "admin"}), "/")
    assert page =~ "Оповещения не работают"
    assert page =~ "MANAGED_FLEET_ALERTS_ENABLED"
    Application.put_env(:bastion, :fleet, notify: true)
    Application.put_env(:bastion, :telegram_bot_token, nil)
    assert Outbox.problem() =~ "бот"
    Application.put_env(:bastion, :telegram_bot_token, "mock")
    Application.put_env(:bastion, :telegram_chat_id, nil)
    Application.put_env(:bastion, :incident_chats, [])
    assert Outbox.problem() =~ "чата"
  end

  test "actual probe and queued Telegram transport, reply and no synchronous send", %{agent: i} do
    owner = self()

    for phase <- 0..1 do
      Req.Test.stub(Bastion.Http, fn
        %{host: "api.telegram.org"} = conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(owner, {:wire, Jason.decode!(body)})
          Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 101 + phase}})

        conn when phase == 0 ->
          Plug.Conn.send_resp(conn, 503, "secret body")

        %{request_path: "/ready"} = conn ->
          Req.Test.json(conn, %{"status" => "ok"})

        conn ->
          Plug.Conn.send_resp(conn, 200, ~s(<div id="app"></div>))
      end)

      row =
        Repo.insert!(%Minute{
          kind: "instance",
          target_id: i.id,
          revision: 0,
          state: "pending",
          minute: Minute.floor_time(time(phase))
        })

      Bastion.Checks.Probe.run(row.id, fn -> time(phase) end)
      refute_received {:wire, _}
      e = List.last(events())
      assert e.version == phase + 1

      for d <- rows(e) do
        assert :ok = Outbox.run(d.id, time(phase))
        assert_receive {:wire, params}
        assert params["chat_id"] == d.recipient
        refute params["text"] =~ "secret body"
        if phase == 1, do: assert(params["reply_parameters"]["message_id"] == 101)
      end
    end
  end

  test "silence is bounded and does not hide a different target", %{n: n, a: a, b: b} do
    until = time(5)
    Repo.update!(Ecto.Changeset.change(n, maintenance: true, silenced_until: until))
    Repo.update!(Ecto.Changeset.change(a, muted_until: DateTime.truncate(until, :second)))
    check(n, 0, "timeout")
    check(a, 0, "site")
    check(b, 0, "api")
    assert [e] = events()
    assert Map.keys(e.facts["issues"]) == [b.id]
    refute Monitoring.silence(Repo.reload!(n), until)
    refute Monitoring.silence(Repo.reload!(a), until)
  end
end
