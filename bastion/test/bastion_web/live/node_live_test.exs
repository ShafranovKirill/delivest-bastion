defmodule BastionWeb.NodeLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Bastion.Nodes

  test "protection metrics render observe state without an apply action", %{conn: conn} do
    {:ok, node, _} = Nodes.create_node("Protected server")

    metrics = %{
      "protection" => %{
        "ssh" => %{"state" => "observe", "active_bans" => nil},
        "http" => %{
          "state" => "observe",
          "active_bans" => 0,
          "observations" => %{
            "window_seconds" => 300,
            "routes" => %{
              "staff_login" => %{"observed" => 2, "rejected" => 0},
              "client_otp" => %{"observed" => 1, "rejected" => 0}
            }
          }
        },
        "bans" => []
      }
    }

    assert :ok =
             Nodes.record_heartbeat(node.id, %{
               "sample_id" => "protection-ui",
               "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
               "version" => "0.5.0",
               "metrics" => metrics,
               "instances" => []
             })

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, view, html} = live(conn, ~p"/nodes/#{node.id}/metrics")
    assert html =~ "Защита SSH и HTTP"
    assert html =~ "Счётчики запросов собраны по всему серверу"
    assert html =~ "Вход сотрудника"
    refute has_element?(view, "form[phx-submit='protection_apply']")
    if path = System.get_env("BASTION_CAPTURE_METRICS_HTML"), do: File.write!(path, html)
    enforce = put_in(metrics, ["protection", "http", "state"], "enforce")

    assert :ok =
             Nodes.record_heartbeat(node.id, %{
               "sample_id" => "protection-ui-2",
               "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
               "version" => "0.5.0",
               "metrics" => enforce,
               "instances" => []
             })

    assert has_element?(view, "form[phx-submit='protection_apply']")
  end

  test "list pagination follows the filtered count and survives refresh", %{conn: conn} do
    for i <- 1..21, do: {:ok, _, _} = Nodes.create_node("Server #{i}")
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, _} = live(conn, ~p"/nodes")
    list |> element("a[aria-label='Следующая страница']") |> render_click()
    assert has_element?(list, "#nodes tbody tr", "Server 9")
    refute has_element?(list, "#nodes tbody tr:nth-child(2)")
    list |> form("#nodes-size", size: "50") |> render_change()
    assert has_element?(list, "#nodes tbody tr:nth-child(21)")
    refute has_element?(list, "[aria-label='Следующая страница']")
    list |> form("#nodes-filters", q: "Server 21", sort: "desc") |> render_change()
    send(list.pid, :refresh_resources)
    assert has_element?(list, "#nodes tbody tr", "Server 21")
    refute has_element?(list, "#nodes tbody tr:nth-child(2)")
    refute has_element?(list, "[data-pagination]")
    list |> element("#nodes-filters a", "Сбросить") |> render_click()
    assert has_element?(list, "[data-pagination]")
  end

  test "owner sees nodes and can command a selected prepared installation", %{conn: conn} do
    instance_id = Ecto.UUID.generate()
    {:ok, node, _} = Nodes.create_node("Test server")
    conn = init_test_session(conn, %{"admin" => "admin"})

    {:ok, _, overview} = live(conn, ~p"/")
    assert overview =~ "Test server"
    {:ok, _, list} = live(conn, ~p"/nodes")
    assert list =~ "Test server"

    {:ok, detail, html} = live(conn, ~p"/nodes/#{node.id}")
    assert html =~ "Подготовленная установка"

    detail
    |> form("#prepare-instance",
      placement: %{
        instance_id: instance_id,
        name: "Pilot A",
        project_name: "pilot-a",
        gateway_port: "18080"
      }
    )
    |> render_submit()

    assert render(detail) =~ "Pilot A"
    detail |> element("button[phx-value-action='stop']") |> render_click()
    assert [%{action: "stop", instance_id: id} = operation] = Nodes.operations_for(instance_id)
    assert id == instance_id

    {:ok, journal, html} = live(conn, ~p"/operations")
    assert html =~ "Pilot A"
    assert html =~ "В очереди"

    render_click(element(journal, "#operation-open-#{operation.id}"))
    assert_patch(journal, ~p"/operations/#{operation.id}")
    sheet = "#journal-detail-#{operation.id}"
    assert has_element?(journal, sheet, "Результат пока недоступен")

    updated =
      operation
      |> Ecto.Changeset.change(status: "error", result: %{"reason" => "Локальный сбой"})
      |> Bastion.Repo.update!()

    send(journal.pid, {:node_operation_updated, updated})
    assert has_element?(journal, sheet, "Локальный сбой")
    assert has_element?(journal, "#operation-#{operation.id}", "Ошибка")

    {:ok, direct, _} = live(conn, ~p"/operations?#{%{operation: operation.id, q: "Pilot A"}}")
    assert has_element?(direct, sheet, "Локальный сбой")
    render_hook(direct, "close_operation")
    assert_patch(direct, ~p"/operations?#{%{q: "Pilot A"}}")
    refute has_element?(direct, sheet)
    assert has_element?(direct, "#operation-#{operation.id}")
    refute has_element?(direct, "#operation-#{operation.id} pre")
  end

  test "registration endpoint consumes token once", %{conn: conn} do
    {:ok, node, token} = Nodes.create_node("Test server")
    payload = %{"token" => token, "protocol_version" => 1}

    body = conn |> post(~p"/node/register", payload) |> json_response(200)
    assert body["node_id"] == node.id
    assert is_binary(body["credential"])
    assert conn |> post(~p"/node/register", payload) |> json_response(401)
  end

  test "SSH form validates identity and retry keeps the same node", %{conn: conn} do
    Application.put_env(:bastion, :node_ssh_runner, Bastion.FakeNodeSshRunner)
    Application.put_env(:bastion, :ssh_test_pid, self())

    on_exit(fn ->
      Application.delete_env(:bastion, :node_ssh_runner)
      Application.delete_env(:bastion, :ssh_test_pid)
    end)

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, _} = live(conn, ~p"/nodes")

    params = %{
      name: "New pilot",
      host: "pilot.example.org",
      port: "22",
      login: "root",
      fingerprint: "SHA256:" <> String.duplicate("B", 43),
      password: "secret"
    }

    list |> element("#open-install-node") |> render_click()

    list
    |> form("#install-node-step", node: Map.take(params, [:name, :host, :port]))
    |> render_submit()

    list
    |> form("#install-node-step", node: Map.take(params, [:login, :password]))
    |> render_submit()

    list |> form("#install-node-step", node: %{fingerprint: "wrong"}) |> render_submit()
    assert Nodes.list_nodes() == []
    assert render(list) =~ "отпечаток Ed25519"

    list
    |> form("#install-node-step", node: %{fingerprint: params.fingerprint})
    |> render_submit()

    assert render(list) =~ "Шаг 4 из 4"
    refute render(list) =~ params.password
    list |> element("#install-node") |> render_click()
    assert_receive {:ssh_started, task, id}
    assert length(Nodes.list_nodes()) == 1
    {:ok, detail, _} = live(conn, ~p"/nodes/#{id}")
    refute has_element?(detail, "#retry-node-install")
    ref = Process.monitor(task)
    send(task, :continue)
    assert_receive {:DOWN, ^ref, :process, ^task, :normal}
    assert has_element?(detail, "#retry-node-install")
    detail |> form("#retry-node-install", node: Map.delete(params, :name)) |> render_submit()
    assert_receive {:ssh_started, task2, ^id}
    assert length(Nodes.list_nodes()) == 1
    ref2 = Process.monitor(task2)
    send(task2, :continue)
    assert_receive {:DOWN, ^ref2, :process, ^task2, :normal}
  end

  test "wizard can cancel without creating a node and manual registration stays secondary", %{
    conn: conn
  } do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, html} = live(conn, ~p"/nodes")
    refute html =~ "Создать токен ручной регистрации"
    list |> element("#open-install-node") |> render_click()

    list
    |> form("#install-node-step",
      node: %{name: "Москва-1", host: "node1.example.com", port: "22"}
    )
    |> render_submit()

    assert render(list) =~ "Шаг 2 из 4"
    list |> element("button[phx-click='close_install']") |> render_click()
    assert Nodes.list_nodes() == []
    refute render(list) =~ "Шаг 2 из 4"
    list |> element("#toggle-manual-registration") |> render_click()
    assert has_element?(list, "#manual-registration h2", "Ручная регистрация")
  end

  test "heartbeat connection and infrastructure readiness are distinct", %{conn: conn} do
    {:ok, node, token} = Nodes.create_node("Dependency server")
    conn = init_test_session(conn, %{"admin" => "admin"})
    payload = %{"token" => token, "protocol_version" => 1}
    assert conn |> post(~p"/node/register", payload) |> json_response(200)

    {:ok, list, _} = live(conn, ~p"/nodes")
    assert render(list) =~ "Ещё не подключался"

    {:ok, detail, _} = live(conn, ~p"/nodes/#{node.id}")
    assert render(detail) =~ "Проверка не завершена"

    node = Bastion.Repo.get!(Bastion.Nodes.Node, node.id)

    node
    |> Ecto.Changeset.change(
      last_seen_at: DateTime.utc_now(),
      install_status: "waiting_dependencies",
      infrastructure: %{
        "ready" => false,
        "checks" => %{"certbot" => false},
        "check_errors" => %{"certbot" => "Нет доступного временного каталога"}
      }
    )
    |> Bastion.Repo.update!()

    {:ok, _list, html} = live(conn, ~p"/nodes")
    assert html =~ "На связи"
    assert html =~ "Требуется настройка"
    refute html =~ "waiting_dependencies"

    {:ok, _detail, html} = live(conn, ~p"/nodes/#{node.id}")
    assert html =~ "Certbot: Нет доступного временного каталога"
  end

  test "SSH key is omitted from confirmation and canceled without installation", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, _} = live(conn, ~p"/nodes")
    list |> element("#open-install-node") |> render_click()

    list
    |> form("#install-node-step",
      node: %{name: "Key server", host: "node1.example.org", port: "22"}
    )
    |> render_submit()

    list |> element("button[phx-value-method='key']") |> render_click()
    secret = "-----BEGIN OPENSSH PRIVATE KEY-----\nexample\n-----END OPENSSH PRIVATE KEY-----"

    list
    |> form("#install-node-step", node: %{login: "root", private_key: secret})
    |> render_submit()

    list
    |> form("#install-node-step", node: %{fingerprint: "SHA256:" <> String.duplicate("B", 43)})
    |> render_submit()

    assert render(list) =~ "Шаг 4 из 4"
    refute render(list) =~ secret
    list |> element("button[phx-click='close_install']") |> render_click()
    assert Nodes.list_nodes() == []
  end

  test "wizard ignores events outside their step and tolerates older infrastructure reports", %{
    conn: conn
  } do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, _} = live(conn, ~p"/nodes")
    list |> element("#open-install-node") |> render_click()
    render_hook(list, "install", %{})
    render_hook(list, "previous_install", %{})
    render_hook(list, "auth_method", %{"method" => "key"})
    assert render(list) =~ "Шаг 1 из 4"
    assert Nodes.list_nodes() == []

    node = %Bastion.Nodes.Node{
      infrastructure: %{"checks" => "older payload", "check_errors" => []}
    }

    assert BastionWeb.NodeLive.Status.check_failures(node) == []
  end
end
