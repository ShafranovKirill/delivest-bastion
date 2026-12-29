defmodule Bastion.ChecksTest do
  use Bastion.DataCase, async: false

  import Bastion.Fixtures

  alias Bastion.Checks.{External, Worker}
  alias Bastion.{Instances, Maintenance}

  setup do
    on_exit(fn ->
      Application.delete_env(:bastion, :telegram_chat_id)
      Application.put_env(:bastion, :telegram_bot_token, nil)
    end)
  end

  defp stub(fun), do: Req.Test.stub(Bastion.Http, fun)

  defp app(conn) do
    case conn.host do
      "api.example.com" -> Req.Test.json(conn, %{"status" => "ok", "version" => "1.0.0"})
      _host -> Plug.Conn.send_resp(conn, 200, ~s(<div id="app"></div>))
    end
  end

  test "external checks request every public host" do
    stub(fn conn ->
      case conn.host do
        "api.example.com" -> Req.Test.json(conn, %{"status" => "ok", "version" => "1.0.0"})
        "site.example.com" -> Plug.Conn.send_resp(conn, 200, ~s(<div id="app"></div>))
        "down.example.com" -> Plug.Conn.send_resp(conn, 503, "down")
      end
    end)

    assert %{
             "api" => %{"ok" => true, "status" => 200},
             "site" => %{"ok" => true, "status" => 200}
           } =
             External.run(%{
               "api" => "api.example.com",
               "site" => "site.example.com",
               "s3" => "s3.example.com"
             })

    assert %{"ok" => false, "status" => 503} =
             External.run(%{"api" => "down.example.com"})["api"]
  end

  test "a 200 answer that is not a ready app fails the check" do
    stub(fn conn -> Plug.Conn.send_resp(conn, 200, "<html>maintenance</html>") end)

    assert %{
             "api" => %{"ok" => false, "status" => 200, "error" => "приложение не готово"},
             "site" => %{"ok" => false, "status" => 200, "error" => "приложение не готово"}
           } =
             External.run(%{
               "api" => "api.example.com",
               "site" => "site.example.com"
             })
  end

  test "the worker stores the health and alerts on changes" do
    Application.put_env(:bastion, :telegram_bot_token, "bot")
    Application.put_env(:bastion, :telegram_chat_id, "42")
    test_pid = self()

    stub(fn
      %{host: "api.telegram.org"} = conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:telegram, Jason.decode!(body)["text"]})
        Req.Test.json(conn, %{"ok" => true})

      %{host: "api.example.com"} = conn ->
        Plug.Conn.send_resp(conn, 502, "")

      conn ->
        app(conn)
    end)

    instance = instance_fixture(%{info: %{"name" => "Pizza"}})
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())

    assert :ok = perform_job()

    assert [%{health: "unknown", down_since: %DateTime{} = down_since}] =
             Instances.list_instances()

    refute_received {:telegram, _}

    assert :ok = perform_job()

    assert [%{health: "down", external: %{"api" => %{"status" => 502}}}] =
             Instances.list_instances()

    assert_received {:telegram,
                     "🔴 Pizza: сайт работает с ошибками\n• API не отвечает снаружи (HTTP 502)"}

    assert [%{started_at: ^down_since}] = Bastion.Downtime.list_incidents(instance.id)

    assert :ok = perform_job()
    refute_received {:telegram, _}

    stub(fn
      %{host: "api.telegram.org"} = conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:telegram, Jason.decode!(body)["text"]})
        Req.Test.json(conn, %{"ok" => true})

      conn ->
        app(conn)
    end)

    assert :ok = perform_job()
    assert_received {:telegram, "✅ Pizza: всё работает\nПростой: " <> _}
    assert [%{ended_at: %DateTime{}}] = Bastion.Downtime.list_incidents(instance.id)
  end

  test "a planned stop and a running command do not raise alarms" do
    Application.put_env(:bastion, :telegram_bot_token, "bot")
    Application.put_env(:bastion, :telegram_chat_id, "42")
    test_pid = self()

    stub(fn
      %{host: "api.telegram.org"} = conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:telegram, Jason.decode!(body)["text"]})
        Req.Test.json(conn, %{"ok" => true})

      conn ->
        Plug.Conn.send_resp(conn, 502, "")
    end)

    instance = instance_fixture(%{info: %{"name" => "Pizza"}})
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    {:ok, _} = Instances.update_checks(instance, %{}, :ok)

    command =
      Repo.insert!(%Bastion.Instances.Command{
        instance_id: instance.id,
        action: "stop",
        status: "running"
      })

    assert :ok = perform_job()
    assert [%{health: "ok"}] = Instances.list_instances()
    refute_received {:telegram, _}

    {:ok, _} = Instances.command_finished(instance.id, command.id, true, "stopped")
    assert [%{stopped_at: %DateTime{}}] = Instances.list_instances()

    assert :ok = perform_job()
    assert [%{health: "stopped"}] = Instances.list_instances()
    assert_received {:telegram, "⏸ Pizza: выключен по плану"}

    start =
      Repo.insert!(%Bastion.Instances.Command{
        instance_id: instance.id,
        action: "start",
        status: "running"
      })

    {:ok, _} = Instances.command_finished(instance.id, start.id, true, "started")
    assert [%{stopped_at: nil}] = Instances.list_instances()
  end

  test "a single failed check is not downtime" do
    Application.put_env(:bastion, :down_confirm_seconds, 50)
    on_exit(fn -> Application.put_env(:bastion, :down_confirm_seconds, 0) end)

    stub(&Plug.Conn.send_resp(&1, 502, ""))
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    {:ok, _} = Instances.update_checks(Instances.get_instance(instance.id), %{}, :ok)
    now = DateTime.utc_now(:second)

    instance
    |> Ecto.Changeset.change(last_seen_at: DateTime.add(now, 180))
    |> Repo.update!()

    Worker.check(Instances.get_instance(instance.id), now)
    Worker.check(Instances.get_instance(instance.id), DateTime.add(now, 30))
    assert [%{health: "ok"}] = Instances.list_instances()

    stub(&app/1)
    Worker.check(Instances.get_instance(instance.id), DateTime.add(now, 60))
    assert [%{health: "ok", down_since: nil}] = Instances.list_instances()
    assert Bastion.Downtime.list_incidents(instance.id) == []

    stub(&Plug.Conn.send_resp(&1, 502, ""))
    Worker.check(Instances.get_instance(instance.id), DateTime.add(now, 120))
    Worker.check(Instances.get_instance(instance.id), DateTime.add(now, 180))
    assert [%{health: "down"}] = Instances.list_instances()
    assert [_incident] = Bastion.Downtime.list_incidents(instance.id)
  end

  test "maintenance checks retain evidence without opening downtime" do
    stub(&Plug.Conn.send_resp(&1, 502, ""))
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    now = DateTime.utc_now(:second)
    {:ok, maintained} = Maintenance.start(instance, 15, now)

    checked = Worker.check(maintained, now)
    assert checked.health == "maintenance"
    assert checked.down_since == nil
    assert checked.external["api"]["status"] == 502
    assert Bastion.Downtime.list_incidents(instance.id) == []

    instance
    |> Ecto.Changeset.change(last_seen_at: DateTime.add(now, 901))
    |> Repo.update!()

    current = Instances.get_instance(instance.id)
    expired = Worker.check(current, DateTime.add(now, 901))
    assert expired.down_since == DateTime.add(now, 901)
    assert Bastion.Downtime.list_incidents(instance.id) == []
  end

  test "a check reads maintenance started during the external request" do
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    now = DateTime.utc_now(:second)

    stub(fn conn ->
      {:ok, _} = Maintenance.start(instance, 15, now)
      Plug.Conn.send_resp(conn, 502, "")
    end)

    checked = Worker.check(Instances.get_instance(instance.id), now)
    assert checked.health == "maintenance"
    assert checked.down_since == nil
    assert Bastion.Downtime.list_incidents(instance.id) == []
  end

  test "the site gets time to start after a restart" do
    stub(&Plug.Conn.send_resp(&1, 502, ""))
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    {:ok, _} = Instances.update_checks(Instances.get_instance(instance.id), %{}, :ok)

    Repo.insert!(%Bastion.Instances.Command{
      instance_id: instance.id,
      action: "restart",
      status: "ok",
      finished_at: DateTime.add(DateTime.utc_now(:second), -30)
    })

    assert :ok = perform_job()
    assert :ok = perform_job()
    assert [%{health: "ok"}] = Instances.list_instances()
    assert Bastion.Downtime.list_incidents(instance.id) == []
  end

  defp perform_job do
    Enum.each(Instances.list_instances(), &Worker.check/1)
  end
end
