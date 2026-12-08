defmodule Bastion.TelegramTest do
  use Bastion.DataCase, async: false

  import Bastion.Fixtures

  alias Bastion.{Alerts, Instances, Maintenance, Nodes}
  alias Bastion.Telegram.Bot
  alias Bastion.Telegram.Screens
  alias BastionWeb.Presence

  @chat 42

  setup do
    Application.put_env(:bastion, :telegram_bot_token, "bot")
    Application.put_env(:bastion, :telegram_chat_id, to_string(@chat))
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      body =
        case Plug.Conn.get_req_header(conn, "content-type") do
          ["application/json" <> _] -> Jason.decode!(body)
          _ -> {:multipart, body}
        end

      send(test_pid, {:telegram, List.last(conn.path_info), body})

      Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 100}})
    end)

    on_exit(fn ->
      Application.delete_env(:bastion, :telegram_chat_id)
      Application.put_env(:bastion, :telegram_bot_token, nil)
    end)
  end

  defp message(text, chat \\ @chat),
    do: %{"update_id" => 1, "message" => %{"chat" => %{"id" => chat}, "text" => text}}

  defp press(data, actor \\ 13) do
    Bot.handle_update(%{
      "update_id" => 2,
      "callback_query" => %{
        "id" => "q1",
        "data" => data,
        "from" => %{"id" => actor, "username" => "kirill"},
        "message" => %{"message_id" => 7, "chat" => %{"id" => @chat}}
      }
    })
  end

  defp buttons(%{"reply_markup" => %{"inline_keyboard" => rows}}),
    do:
      for(
        row <- rows,
        button <- row,
        do: {button["text"], button["callback_data"] || button["url"]}
      )

  defp healthy(attrs) do
    instance = instance_fixture(%{info: attrs})
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    Instances.get_instance(instance.id)
  end

  defp bring_online(instance) do
    test_pid = self()

    spawn_link(fn ->
      Instances.subscribe_commands(instance.id)
      {:ok, _} = Presence.track_agent(self(), instance.id)
      send(test_pid, :online)

      receive do
        {:push_command, command} -> send(test_pid, {:agent_got, command.action, command.args})
      end

      Process.sleep(:infinity)
    end)

    assert_receive :online
  end

  test "strangers only learn their chat id" do
    Bot.handle_update(message("/start", 1))
    assert_received {:telegram, "sendMessage", %{"chat_id" => 1, "text" => text} = body}
    assert text =~ "ID чата: 1"
    refute body["reply_markup"]
  end

  test "the start shows health after each franchise name and links to the overview" do
    alpha = healthy(%{"name" => "Alpha"})
    pizza = instance_fixture(%{info: %{"name" => "Pizza <North>"}})

    Bot.handle_update(message("/start"))
    assert_received {:telegram, "sendMessage", %{"text" => "<b>Все франшизы</b>"} = list}

    assert [
             [%{"text" => "Обзор", "callback_data" => "fleet"}],
             [%{"text" => "Alpha 🟢", "callback_data" => "i:" <> alpha.id}],
             [%{"text" => "Pizza <North> 🔴", "callback_data" => "i:" <> pizza.id}]
           ] == list["reply_markup"]["inline_keyboard"]
  end

  test "the overview summarizes nodes and franchises and links back to the list" do
    {:ok, node, token} = Nodes.create_node("Connected")
    {:ok, _, _} = Nodes.register(token, 1)

    Nodes.get_node(node.id)
    |> Ecto.Changeset.change(last_seen_at: DateTime.utc_now())
    |> Repo.update!()

    {:ok, _, _} = Nodes.create_node("Disconnected")
    healthy(%{"name" => "Alpha"})
    instance_fixture(%{info: %{"name" => "Unknown"}})
    planned = healthy(%{"name" => "Maintenance"})
    {:ok, _} = Maintenance.start(planned, 30)

    press("fleet")
    assert_received {:telegram, "editMessageText", %{"text" => text} = overview}

    assert text ==
             "<b>Обзор</b>\n<b>Ноды</b> · 2 · на связи 1 · без связи 1\n" <>
               "<b>Франшизы</b> · 3 · в работе 1 · нет свежих данных 1 · на обслуживании 1"

    assert buttons(overview) == [{"Все франшизы", "l"}]
  end

  test "all franchises remain reachable when the list spans multiple pages" do
    for number <- 10..50 do
      instance_fixture(%{info: %{"name" => "Franchise #{number}"}})
    end

    press("l:1")

    assert_received {:telegram, "editMessageText",
                     %{"text" => "<b>Все франшизы</b> · 2/2"} = list}

    assert [{"Обзор", "fleet"}, {"Franchise 50 🔴", "i:" <> _}, {"Назад", "l:0"}] = buttons(list)
  end

  test "a text finds the site and its card links the site and the admin" do
    healthy(%{"name" => "Pizza"})
    healthy(%{"name" => "Sushi"})

    Bot.handle_update(message("piz"))
    assert_received {:telegram, "sendMessage", %{"text" => text} = card}
    assert text =~ "<b>Pizza</b>\n\n<b>Состояние</b> · Работает"
    assert text =~ "диск 40% · бэкапов нет · аптайм 30 дн 100%"
    assert {"Сайт", "https://site.example.com/"} in buttons(card)
    assert {"Админка", "https://api.example.com/staff"} in buttons(card)
    assert {"Все франшизы", "l"} in buttons(card)

    Bot.handle_update(message("nothing"))
    assert_received {:telegram, "sendMessage", %{"text" => "Не нашёл «nothing»." <> _}}
  end

  @tag :tmp_dir
  test "managed cards distinguish site and heartbeat and the pinned confirmation queues only once",
       %{tmp_dir: dir} do
    {:ok, node, token} = Nodes.create_node("Pilot")
    {:ok, _, _} = Nodes.register(token, 1)
    id = Ecto.UUID.generate()
    hosts = %{"site" => "pizza.example.com", "admin" => "admin.pizza.example.com"}
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Managed Pizza", hosts, "managed-pizza", 18080)
    instance = Instances.get_instance(id)

    {:ok, _} =
      Instances.update_checks(
        instance,
        %{"site" => %{"ok" => true}, "api" => %{"ok" => true}},
        :ok
      )

    Nodes.placement_for(id)
    |> Ecto.Changeset.change(observed_state: "running", observed_release: "1.2.0")
    |> Repo.update!()

    ref = self()
    path = Path.join(dir, "delivest-deploy-1.3.0.tar.gz")
    policy = Jason.encode!(%{"base_version" => "1.2.0", "compatibility" => "compatible"})

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"managed-upgrade.json", policy}], [
        :compressed
      ])

    package = File.read!(path)
    digest = Base.encode16(:crypto.hash(:sha256, package), case: :lower)

    Req.Test.stub(Bastion.Http, fn conn ->
      case conn.host do
        "api.github.com" ->
          Req.Test.json(conn, %{
            "tag_name" => "v1.3.0",
            "draft" => false,
            "prerelease" => false,
            "published_at" => "2026-11-28T09:00:00Z",
            "assets" => [
              %{
                "name" => "delivest-deploy-1.3.0.tar.gz",
                "digest" => "sha256:" <> digest,
                "browser_download_url" =>
                  "https://github.com/ShafranovKirill/delivest/releases/download/v1.3.0/delivest-deploy-1.3.0.tar.gz"
              }
            ]
          })

        "github.com" ->
          Plug.Conn.send_resp(conn, 200, package)

        _ ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(ref, {:telegram, List.last(conn.path_info), Jason.decode!(body)})
          Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 7}})
      end
    end)

    press("i:" <> id)
    assert_receive {:telegram, "editMessageText", card}
    assert card["text"] =~ "<b>Витрина</b> · Работает"
    assert card["text"] =~ "<b>Сервер</b> · Нет связи"
    assert {"Обновить Delivest", "ma:" <> id} in buttons(card)

    assert buttons(card) == [
             {"Обновить Delivest", "ma:" <> id},
             {"Открыть в Бастионе", BastionWeb.Endpoint.url() <> "/instances/" <> id},
             {"Админка", "https://admin.pizza.example.com/staff"},
             {"Сайт", "https://pizza.example.com/"},
             {"Все франшизы", "l"}
           ]

    press("ma:" <> id)
    assert_receive {:telegram, "editMessageText", confirm}
    assert confirm["text"] =~ "Managed Pizza · v1.3.0"
    assert [{"Подтвердить", callback}, _] = buttons(confirm)

    press(callback, 999)
    assert Nodes.operations_for(id) == []

    press(callback)
    assert_receive {:telegram, "editMessageText", pending}
    assert pending["text"] =~ "В очереди"
    press(callback)
    assert_receive {:telegram, "editMessageText", _replayed}
    assert [operation] = Nodes.operations_for(id)
    assert operation.args["release_version"] == "1.3.0"

    assert {:ok, failed} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "error",
               "result" => %{"reason" => "release check failed"}
             })

    Bot.node_operation_updated(failed)
    assert_receive {:telegram, "editMessageText", failed_card}
    assert failed_card["text"] =~ "Обновление Delivest · Ошибка"
    refute failed_card["text"] =~ "release check failed"

    press("ma:" <> id)
    assert_receive {:telegram, "editMessageText", retry}
    assert [{"Подтвердить", new_confirmation}, _] = buttons(retry)
    assert new_confirmation != callback
    press(new_confirmation)
    assert_receive {:telegram, "editMessageText", _queued_retry}
    assert [second_operation, ^failed] = Nodes.operations_for(id)

    assert {:ok, successful} =
             Nodes.update_operation(node.id, second_operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{"release_version" => "1.3.0"}
             })

    Bot.node_operation_updated(%{successful | progress: %{"stage" => "executing"}})
    assert_receive {:telegram, "editMessageText", final_card}
    assert final_card["text"] =~ "Обновление Delivest · Успешно"
    assert final_card["text"] =~ "Установлена 1.3.0"
    refute final_card["text"] =~ "актуальная версия"
    refute final_card["text"] =~ "executing"
    assert Nodes.placement_for(id).observed_release == "1.3.0"
  end

  test "planned maintenance renders in list and card without an alert" do
    instance = healthy(%{"name" => "Pizza"})
    {:ok, maintained} = Maintenance.start(instance, 30)

    {list, _buttons} = Screens.instances([maintained])
    {card, _buttons} = Screens.instance(maintained)

    assert list == "<b>Все франшизы</b>"
    assert card =~ "<b>Состояние</b> · Обслуживание"

    assert Alerts.message(maintained, %{level: :maintenance, problems: []}) ==
             "🛠 Pizza: обслуживание"

    assert :skipped =
             Alerts.health_changed(maintained, "down", %{level: :maintenance, problems: []})

    refute_received {:telegram, _, _}
  end

  test "the card leaves out links to hosts telegram would reject" do
    instance =
      healthy(%{
        "name" => "Pizza",
        "hosts" => %{"api" => "https://api.example.com", "site" => "localhost"}
      })

    press("i:" <> instance.id)
    assert_received {:telegram, "editMessageText", card}
    refute Enum.any?(buttons(card), fn {text, _} -> text == "Сайт" end)
    assert {"Админка", "https://api.example.com/staff"} in buttons(card)
  end

  test "a screen telegram rejects tells why instead of doing nothing" do
    instance = healthy(%{"name" => "Pizza"})
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:telegram, List.last(conn.path_info), Jason.decode!(body)})

      case List.last(conn.path_info) do
        "editMessageText" ->
          conn
          |> Plug.Conn.put_status(400)
          |> Req.Test.json(%{"ok" => false, "description" => "Bad Request: BUTTON_URL_INVALID"})

        _ ->
          Req.Test.json(conn, %{"ok" => true, "result" => true})
      end
    end)

    press("i:" <> instance.id)

    assert_received {:telegram, "answerCallbackQuery",
                     %{"text" => "Telegram: Bad Request: BUTTON_URL_INVALID"}}
  end

  test "the compact card omits rollback, logs and details" do
    instance = healthy(%{"name" => "Pizza"})

    {:ok, _} =
      Instances.record_heartbeat(
        instance.id,
        Map.put(healthy_status(), "rollback", %{"revision" => "abc1234"})
      )

    bring_online(instance)

    press("i:" <> instance.id)
    assert_received {:telegram, "editMessageText", card}

    refute Enum.any?(buttons(card), fn {label, _} ->
             label in ["⏪ Откатить", "📜 Логи", "ℹ️ Подробнее"]
           end)
  end

  test "a restart from the card shows its progress and result in the card" do
    instance = healthy(%{"name" => "Pizza"})
    bring_online(instance)

    press("e:" <> instance.id)
    assert_received {:telegram, "editMessageText", more}
    assert {"Перезапустить", "a:restart:" <> instance.id} in buttons(more)

    press("a:restart:" <> instance.id)
    assert_received {:telegram, "editMessageText", %{"text" => "Перезапустить <b>Pizza</b>?"}}
    refute_received {:agent_got, _, _}

    press("y:restart:" <> instance.id)
    assert_receive {:agent_got, "restart", %{}}
    assert_received {:telegram, "editMessageText", %{"message_id" => 7, "text" => text}}
    assert text =~ "Перезапуск…"

    [command] = Instances.list_commands(instance.id)
    assert command.requested_by == "telegram:@kirill"
    {:ok, command} = Instances.command_finished(instance.id, command.id, true, "")

    Bot.command_updated(command)
    assert_received {:telegram, "editMessageText", %{"message_id" => 7, "text" => text}}
    assert text =~ "Перезапуск — готово"
    refute text =~ "Перезапуск…"
    refute_received {:telegram, "sendMessage", _}
  end

  test "old log buttons cannot request logs or deliver them to Telegram" do
    instance = healthy(%{"name" => "Pizza"})
    bring_online(instance)

    for callback <- ["logs:" <> instance.id, "a:logs:" <> instance.id, "y:logs:" <> instance.id] do
      press(callback)
      assert_received {:telegram, "answerCallbackQuery", _}
    end

    assert Instances.list_commands(instance.id) == []
    refute_received {:agent_got, _, _}

    assert :skipped =
             Bot.command_updated(%Instances.Command{
               id: Ecto.UUID.generate(),
               instance_id: instance.id,
               action: "logs",
               status: "ok",
               requested_by: "telegram:@kirill"
             })

    refute_received {:telegram, "sendDocument", _}
  end

  test "commands from the web are reported, the requester only in a group" do
    instance = instance_fixture(%{info: %{"name" => "Pizza"}})

    update =
      Repo.insert!(%Instances.Command{
        instance_id: instance.id,
        action: "update",
        status: "error",
        output: "pull denied",
        requested_by: "admin"
      })

    Bot.command_updated(update)
    assert_received {:telegram, "sendMessage", %{"text" => text} = sent}
    assert text == "<b>Pizza: Обновление</b> — ошибка\n<pre>pull denied</pre>"
    assert [{"Открыть", "o:" <> _}] = buttons(sent)

    Application.put_env(:bastion, :telegram_chat_id, "-100")
    Bot.command_updated(update)
    assert_received {:telegram, "sendMessage", %{"text" => text}}
    assert text =~ "ошибка (admin)"

    for action <- ["env_read", "status", "logs"] do
      assert :skipped =
               Bot.command_updated(%Instances.Command{
                 id: Ecto.UUID.generate(),
                 instance_id: instance.id,
                 action: action,
                 status: "ok",
                 requested_by: "admin"
               })
    end

    assert :skipped = Bot.command_updated(%{update | status: "running"})
  end

  test "an alert opens the card in a new message and keeps its own text" do
    instance = healthy(%{"name" => "Pizza"})

    press("o:" <> instance.id)
    refute_received {:telegram, "editMessageText", _}
    assert_received {:telegram, "sendMessage", %{"text" => text, "reply_parameters" => reply}}
    assert text =~ "<b>Pizza</b>"
    assert reply["message_id"] == 7
  end

  test "a recovery answers the alert and marks it as resolved" do
    instance = healthy(%{"name" => "Pizza"})

    Alerts.health_changed(instance, "ok", %{level: :down, problems: ["API"]})
    assert_received {:telegram, "sendMessage", %{"text" => "🔴 Pizza" <> _} = alert}
    assert {"🔕 Тихо 1 ч", "mute:" <> instance.id} in buttons(alert)

    Alerts.health_changed(instance, "down", %{level: :ok, problems: []})
    assert_received {:telegram, "sendMessage", %{"text" => "✅ Pizza" <> _} = recovery}
    assert recovery["reply_parameters"]["message_id"] == 100
    assert_received {:telegram, "editMessageText", %{"message_id" => 100, "text" => text}}
    assert text =~ "• API\n\n✅ Решено через"
  end

  test "a muted site stays silent for an hour" do
    instance = healthy(%{"name" => "Pizza"})

    press("mute:" <> instance.id)
    assert_received {:telegram, "answerCallbackQuery", %{"text" => "Pizza: тихо на час"}}
    assert_received {:telegram, "editMessageReplyMarkup", _}

    instance = Instances.get_instance(instance.id)
    assert :muted = Alerts.notify(instance, "🔥 Pizza: процессор", open: "cpu")
    refute_received {:telegram, "sendMessage", _}

    press("i:" <> instance.id)
    assert_received {:telegram, "editMessageText", %{"text" => text}}
    assert text =~ "Без уведомлений до"

    press("e:" <> instance.id)
    assert_received {:telegram, "editMessageText", more}
    assert {"Включить уведомления", "cm:" <> instance.id} in buttons(more)
  end

  test "a failed CRM order can be hidden from its alert" do
    instance = healthy(%{"name" => "Pizza"})

    Bastion.CrmAlerts.check(instance.id, [
      %{"id" => 5, "number" => "17", "status" => "failed", "attempts" => 3}
    ])

    assert_received {:telegram, "sendMessage", alert}
    assert {"🙈 Скрыть заказ", "cx:#{instance.id}:5"} in buttons(alert)

    press("cx:#{instance.id}:5")
    assert_received {:telegram, "answerCallbackQuery", %{"text" => "Заказ скрыт"}}
    assert Instances.get_instance(instance.id).crm_dismissed == ["5"]
  end

  test "the details show containers, uptime and incidents" do
    instance = healthy(%{"name" => "Pizza"})
    Bastion.Downtime.track(instance, %{level: :down, problems: ["API"]})

    press("x:" <> instance.id)
    assert_received {:telegram, "editMessageText", %{"text" => text}}
    assert text =~ "✅ server"
    assert text =~ ~s(site: <a href="https://site.example.com">)
    assert text =~ "<b>Аптайм</b>"
    assert text =~ "(идёт)"
  end

  test "a repeated stale confirmation cannot start a second concurrent command" do
    instance = healthy(%{"name" => "Pizza"})
    bring_online(instance)
    press("y:restart:" <> instance.id)
    assert_receive {:agent_got, "restart", %{}}
    press("y:restart:" <> instance.id)
    refute_received {:agent_got, "restart", _}
    assert length(Instances.list_commands(instance.id)) == 1

    assert_received {:telegram, "answerCallbackQuery",
                     %{"text" => "Уже выполняется команда. Дождитесь результата."}}
  end

  test "webhook acknowledgement avoids a second outbound API call" do
    instance = healthy(%{"name" => "Pizza"})

    update = %{
      "_telegram_acknowledged" => true,
      "callback_query" => %{
        "id" => "already-answered",
        "data" => "i:" <> instance.id,
        "message" => %{"message_id" => 7, "chat" => %{"id" => @chat}}
      }
    }

    Bot.handle_update(update)
    assert_received {:telegram, "editMessageText", %{"message_id" => 7}}
    refute_received {:telegram, "answerCallbackQuery", _}
  end

  test "ordinary navigation acknowledges before editing the card" do
    instance = healthy(%{"name" => "Pizza"})
    press("i:" <> instance.id)
    assert_receive {:telegram, method, _}
    assert method == "answerCallbackQuery"
    assert_receive {:telegram, "editMessageText", _}
    refute_received {:telegram, _, _}
  end

  test "the server polls updates and answers them" do
    Application.put_env(:bastion, :telegram_polling, true)
    on_exit(fn -> Application.put_env(:bastion, :telegram_polling, false) end)
    Req.Test.set_req_test_to_shared()
    on_exit(&Req.Test.set_req_test_to_private/0)
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      body = Jason.decode!(body)
      send(test_pid, {:telegram, List.last(conn.path_info), body})

      result =
        case {List.last(conn.path_info), body["offset"]} do
          {"getUpdates", nil} ->
            [message("/start")]

          {"getUpdates", _offset} ->
            send(test_pid, {:poll_waiting, self()})

            receive do
              :release_poll -> []
            end

          _ ->
            %{}
        end

      Req.Test.json(conn, %{"ok" => true, "result" => result})
    end)

    start_supervised!(Bastion.Telegram.Server)

    assert_receive {:telegram, "setMyCommands", %{"commands" => [%{"command" => "sites"}]}}
    assert_receive {:telegram, "getUpdates", %{"offset" => 2, "allowed_updates" => allowed}}
    assert allowed == ["message", "callback_query"]
    assert_receive {:poll_waiting, poll_pid}
    on_exit(fn -> Process.exit(poll_pid, :kill) end)
    assert %{success: 1} = Oban.drain_queue(queue: :telegram)
    assert_received {:telegram, "sendMessage", %{"chat_id" => @chat, "text" => text}}
    assert text == "<b>Все франшизы</b>\nФраншиз пока нет."
  end
end
