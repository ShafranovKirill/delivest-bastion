defmodule Bastion.PaymentReminderWorkerTest do
  use Bastion.DataCase, async: false
  import Bastion.Fixtures
  alias Bastion.{Instances, PaymentReminderWorker, PaymentReminder, Repo}
  alias Bastion.TelegramDelivery

  setup do
    previous = Application.get_env(:bastion, :telegram_bot_token)
    chat = Application.get_env(:bastion, :telegram_chat_id)
    Application.put_env(:bastion, :telegram_bot_token, "test-token")
    Application.put_env(:bastion, :telegram_chat_id, "123")

    on_exit(fn ->
      Application.put_env(:bastion, :telegram_bot_token, previous)
      Application.put_env(:bastion, :telegram_chat_id, chat)
    end)

    :ok
  end

  test "only today's payment gets one reminder, including after repeated runs and date edits" do
    due = instance_fixture()
    future = instance_fixture()
    overdue = instance_fixture()
    Instances.update_client(due, %{payment_due_on: ~D[2026-11-06]})
    Instances.update_client(future, %{payment_due_on: ~D[2026-11-07]})
    Instances.update_client(overdue, %{payment_due_on: ~D[2026-11-05]})
    owner = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(owner, {:telegram, Jason.decode!(body)})

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{ok: true, result: %{message_id: 1}}))
    end)

    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 05:59:00Z])
    refute_receive {:telegram, _}
    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 06:00:00Z])
    assert_receive {:telegram, %{"text" => text, "chat_id" => "123"}}
    assert text == "Франшиза «#{due.name}» должна сегодня оплатить подписку."
    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 07:00:00Z])
    Instances.update_client(Instances.get_instance(due.id), %{payment_due_on: ~D[2026-11-07]})
    Instances.update_client(Instances.get_instance(due.id), %{payment_due_on: ~D[2026-11-06]})
    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 08:00:00Z])
    refute_receive {:telegram, _}

    assert [
             %PaymentReminder{
               instance_id: id,
               due_on: ~D[2026-11-06],
               state: "delivered",
               telegram_message_id: 1
             }
           ] = Repo.all(PaymentReminder)

    assert id == due.id
  end

  test "Telegram failures are not marked delivered and can be retried" do
    due = instance_fixture()
    Instances.update_client(due, %{payment_due_on: ~D[2026-11-06]})

    Req.Test.stub(
      Bastion.Http,
      &(&1
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(400, Jason.encode!(%{ok: false, description: "bad request"})))
    )

    assert {:error, {:telegram_rejected, 400}} =
             PaymentReminderWorker.deliver_due(~U[2026-11-06 06:00:00Z])

    assert [%PaymentReminder{state: "failed", telegram_message_id: nil}] =
             Repo.all(PaymentReminder)

    Req.Test.stub(
      Bastion.Http,
      &(&1
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, Jason.encode!(%{ok: true, result: %{message_id: 1}})))
    )

    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 06:05:00Z])

    assert [%PaymentReminder{state: "delivered", telegram_message_id: 1}] =
             Repo.all(PaymentReminder)
  end

  test "the Moscow date boundary does not send an overdue reminder" do
    instance = instance_fixture()
    Instances.update_client(instance, %{payment_due_on: ~D[2026-11-06]})
    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 21:00:00Z])
    assert Repo.all(PaymentReminder) == []
  end

  test "an enclosing transaction cannot send a reminder that rolls back" do
    instance = instance_fixture()
    Instances.update_client(instance, %{payment_due_on: ~D[2026-11-06]})
    owner = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(owner, :telegram)
      Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 17}})
    end)

    now = ~U[2026-11-06 06:00:00Z]

    assert {:error, :rollback} =
             Repo.transaction(fn ->
               assert {:error, :transaction_open} = PaymentReminderWorker.deliver_due(now)
               Repo.rollback(:rollback)
             end)

    refute_received :telegram
    assert Repo.aggregate(PaymentReminder, :count) == 0
    assert :ok = PaymentReminderWorker.deliver_due(now)
    assert_received :telegram
  end

  test "a reminder inserted using the old schema already counts as delivered" do
    instance = instance_fixture()
    Instances.update_client(instance, %{payment_due_on: ~D[2026-11-06]})

    Repo.insert_all(PaymentReminder, [
      %{instance_id: instance.id, due_on: ~D[2026-11-06], inserted_at: DateTime.utc_now(:second)}
    ])

    Req.Test.stub(Bastion.Http, fn _conn -> flunk("The reminder was already delivered") end)
    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 06:00:00Z])
    assert [%PaymentReminder{state: "delivered"}] = Repo.all(PaymentReminder)
  end

  test "a crash after the request leaves an attempt for review without another send" do
    instance = instance_fixture()
    Instances.update_client(instance, %{payment_due_on: ~D[2026-11-06]})
    owner = self()

    Req.Test.stub(Bastion.Http, fn _conn ->
      send(owner, :telegram)
      raise "interrupted after the request"
    end)

    assert_raise RuntimeError, "interrupted after the request", fn ->
      PaymentReminderWorker.deliver_due(~U[2026-11-06 06:00:00Z])
    end

    assert_received :telegram

    assert [%PaymentReminder{state: "sending", attempted_at: attempted_at}] =
             Repo.all(PaymentReminder)

    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 06:05:00Z])
    refute_received :telegram

    TelegramDelivery.review_stale(PaymentReminder, DateTime.add(attempted_at, 120, :second))

    assert [%PaymentReminder{state: "unknown", telegram_message_id: nil}] =
             Repo.all(PaymentReminder)

    assert :ok = PaymentReminderWorker.deliver_due(~U[2026-11-06 06:10:00Z])
    refute_received :telegram
  end
end

defmodule Bastion.PaymentReminderConcurrencyTest do
  use ExUnit.Case, async: false

  import Bastion.Fixtures
  alias Bastion.{Instances, PaymentReminder, PaymentReminderWorker, Repo}
  alias Ecto.Adapters.SQL.Sandbox

  test "a blocked send does not lock the instance or permit a second send" do
    previous_token = Application.get_env(:bastion, :telegram_bot_token)
    previous_chat = Application.get_env(:bastion, :telegram_chat_id)
    Application.put_env(:bastion, :telegram_bot_token, "test-token")
    Application.put_env(:bastion, :telegram_chat_id, "123")

    now = ~U[2026-11-06 06:00:00Z]
    caller = self()

    instance =
      Sandbox.unboxed_run(Repo, fn ->
        instance = instance_fixture()
        {:ok, instance} = Instances.update_client(instance, %{payment_due_on: ~D[2026-11-06]})
        instance
      end)

    on_exit(fn ->
      Application.put_env(:bastion, :telegram_bot_token, previous_token)
      Application.put_env(:bastion, :telegram_chat_id, previous_chat)
      Sandbox.unboxed_run(Repo, fn -> Repo.delete!(instance) end)
    end)

    Req.Test.stub(Bastion.Http, fn conn ->
      send(caller, :sending)

      receive do
        :unblock -> Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 21}})
      after
        3_000 -> raise "test did not release Telegram"
      end
    end)

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn -> PaymentReminderWorker.deliver_due(now) end)
      end)

    try do
      assert_receive :sending, 1_000

      other =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            assert {:ok, _} = Instances.update_client(instance, %{contact_phone: "+79991110000"})
            PaymentReminderWorker.deliver_due(now)
          end)
        end)

      assert :ok = Task.await(other, 1_000)
      refute_received :sending
    after
      send(task.pid, :unblock)
    end

    assert :ok = Task.await(task)

    assert %PaymentReminder{state: "delivered", telegram_message_id: 21} =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.get_by!(PaymentReminder, instance_id: instance.id)
             end)
  end
end
