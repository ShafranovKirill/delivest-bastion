defmodule BastionWeb.InstanceLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest, except: [live: 2]
  import Bastion.Fixtures

  alias Bastion.Instances
  alias BastionWeb.Presence

  setup do
    Req.Test.set_req_test_to_shared()
    Req.Test.stub(Bastion.Http, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)
    :ok
  end

  defp stub_latest(version) do
    Req.Test.stub(Bastion.Http, fn conn ->
      assert conn.request_path == "/repos/ShafranovKirill/delivest/releases/latest"

      Plug.Conn.send_resp(
        conn,
        200,
        Jason.encode!(%{
          "tag_name" => "v#{version}",
          "draft" => false,
          "prerelease" => false,
          "published_at" => "2026-11-23T00:00:00Z"
        })
      )
    end)
  end

  defp log_in(conn), do: init_test_session(conn, %{"admin" => "admin"})

  defp live(conn, path) do
    case Phoenix.LiveViewTest.live(conn, path) do
      {:ok, view, _html} = result ->
        render_async(view, 1_000)
        result

      other ->
        other
    end
  end

  defp bring_online(instance) do
    test_pid = self()

    pid =
      spawn_link(fn ->
        Instances.subscribe_commands(instance.id)
        {:ok, _} = Presence.track_agent(self(), instance.id)
        send(test_pid, :online)

        receive_loop = fn loop ->
          receive do
            {:push_command, command} -> send(test_pid, {:agent_got, command.action, command.args})
          end

          loop.(loop)
        end

        receive_loop.(receive_loop)
      end)

    assert_receive :online
    pid
  end

  test "mobile card distinguishes unavailable source from confirmed empty registry", %{conn: conn} do
    {:ok, node, _} = Bastion.Nodes.create_node("mobile-pilot")
    id = Ecto.UUID.generate()

    {:ok, placement} =
      Bastion.Nodes.prepare_instance(node.id, id, "Mobile Pilot", %{}, "mobile-pilot", 20_080)

    placement =
      placement
      |> Ecto.Changeset.change(state: "active", observed_at: DateTime.utc_now())
      |> Bastion.Repo.update!()

    Bastion.MobileRegistry.observe(id, placement.id, %{"status" => "unavailable"})

    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{id}?tab=settings")
    assert has_element?(view, "#mobile-registry-status", "Источник недоступен")
    refute has_element?(view, "#mobile-registry-empty")

    snapshot = %{
      "instance_id" => id,
      "placement_revision" => placement.revision,
      "registry_revision" => 1,
      "format_version" => 1,
      "observed_at" => "2026-12-01T10:00:00Z",
      "applications" => []
    }

    assert {:ok, :accepted} = Bastion.MobileRegistry.receive_snapshot(node.id, snapshot)
    send(view.pid, :nodes_updated)
    assert has_element?(view, "#mobile-registry-empty", "Регистраций нет")

    Bastion.MobileRegistry.observe(id, placement.id, %{"status" => "unavailable"})
    placement |> Ecto.Changeset.change(observed_at: nil) |> Bastion.Repo.update!()
    send(view.pid, :nodes_updated)
    assert has_element?(view, "#mobile-registry-status", "Устарел")
    assert has_element?(view, "#mobile-registry-empty", "В последнем снимке регистраций не было")
  end

  test "pages require a login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/")
    assert redirected_to(get(conn, ~p"/")) == ~p"/login"
  end

  test "login with the configured credentials", %{conn: conn} do
    conn = post(conn, ~p"/login", %{"session" => %{"login" => "admin", "password" => "nope"}})
    assert html_response(conn, 200) =~ "Неверный логин или пароль"

    conn =
      post(build_conn(), ~p"/login", %{"session" => %{"login" => "admin", "password" => "secret"}})

    assert redirected_to(conn) == ~p"/"
  end

  test "changing the configured admin revokes an open instance page", %{conn: conn} do
    instance = instance_fixture()
    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{instance.id}/settings")
    assert has_element?(view, "#admin-credentials")

    previous = Application.get_env(:bastion, :admin_login)
    on_exit(fn -> Application.put_env(:bastion, :admin_login, previous) end)
    Application.put_env(:bastion, :admin_login, "replacement-admin")

    send(view.pid, :tick)
    assert_redirect(view, ~p"/login")

    assert {:error, {:redirect, %{to: "/login"}}} =
             Phoenix.LiveViewTest.live(log_in(conn), ~p"/instances/#{instance.id}/settings")
  end

  test "logout broadcasts disconnect to the current live session", %{conn: conn} do
    conn =
      post(conn, ~p"/login", %{"session" => %{"login" => "admin", "password" => "secret"}})

    socket_id = get_session(conn, :live_socket_id)
    assert is_binary(socket_id)
    :ok = Phoenix.PubSub.subscribe(Bastion.PubSub, socket_id)

    conn = delete(conn, ~p"/logout")
    assert redirected_to(conn) == ~p"/login"
    assert_received %Phoenix.Socket.Broadcast{topic: ^socket_id, event: "disconnect"}
  end

  test "changing the route to another instance remounts with its own state", %{conn: conn} do
    first = instance_fixture(%{info: %{"name" => "First private instance"}})
    second = instance_fixture(%{info: %{"name" => "Second private instance"}})
    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{first.id}/settings")
    assert has_element?(view, "#staff-header-page-title", "First private instance")

    destination = ~p"/instances/#{second.id}/settings?#{%{q: "second", operation: "old"}}"
    render_patch(view, destination)
    assert_redirect(view, destination)

    {:ok, second_view, _} = live(log_in(conn), destination)
    assert has_element?(second_view, "#staff-header-page-title", "Second private instance")
    refute has_element?(second_view, "#staff-header-page-title", "First private instance")
  end

  test "domain panel rejects a binding from another instance for every action", %{conn: conn} do
    {:ok, node, _} = Bastion.Nodes.create_node("binding-scope")
    current_id = Ecto.UUID.generate()
    other_id = Ecto.UUID.generate()

    {:ok, _} =
      Bastion.Nodes.prepare_instance(node.id, current_id, "Current", %{}, "current", 20_101)

    {:ok, _} = Bastion.Nodes.prepare_instance(node.id, other_id, "Other", %{}, "other", 20_102)

    {:ok, domain} =
      Bastion.Domains.create_domain(%{"hostname" => "other.example.org", "dns_mode" => "external"})

    {:ok, foreign} = Bastion.Domains.reserve(domain.id, other_id, "site", true)
    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{current_id}/settings")

    for action <-
          ~w(managed_release_domain managed_prepare_domain managed_confirm_browser managed_activate_domain) do
      render_click(view, action, %{"binding-id" => foreign.id})
      assert has_element?(view, "[role=alert]", "Адрес не принадлежит франшизе")
    end

    assert Bastion.Nodes.operations_for(other_id) == []
  end

  test "late panel messages and release results from the previous selection are ignored" do
    current_id = Ecto.UUID.generate()
    previous_id = Ecto.UUID.generate()
    request = make_ref()
    environment = BastionWeb.InstanceLive.EnvironmentPanelState.new()

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        instance: %{id: current_id},
        environment: %{environment | request_id: "old-request"},
        managed_release_request: request
      }
    }

    assert {:noreply, ^socket} =
             BastionWeb.InstanceLive.Show.handle_info(
               {:backup_updated, %{instance_id: previous_id}},
               socket
             )

    assert {:noreply, ^socket} =
             BastionWeb.InstanceLive.Show.handle_info(
               {:snapshot_updated, %{instance_id: previous_id}},
               socket
             )

    assert {:noreply, ^socket} =
             BastionWeb.InstanceLive.Show.handle_info(
               {:env_loaded, %{id: "old-request", instance_id: previous_id}, "SECRET=old"},
               socket
             )

    assert {:noreply, ^socket} =
             BastionWeb.InstanceLive.Show.handle_async(
               {:managed_latest, previous_id, request},
               {:ok, {:ok, %{version: "old"}}},
               socket
             )
  end

  test "lists instances with their state and updates live", %{conn: conn} do
    instance = instance_fixture(%{info: %{"name" => "Pizza North"}})
    {:ok, lv, html} = live(log_in(conn), ~p"/instances")

    assert html =~ "Pizza North"
    assert has_element?(lv, "#managed-create-open")
    refute has_element?(lv, "#managed-create-form")
    refute has_element?(lv, "#update-all")
    refute has_element?(lv, "main h1", "Франшизы")
    assert has_element?(lv, "#instances thead th", "Ссылки")
    assert has_element?(lv, "#instances thead th", "Сайт")

    assert has_element?(
             lv,
             "#instances tbody[phx-update='stream'] #instance-#{instance.id} > td:last-child",
             "Админка"
           )

    assert has_element?(
             lv,
             "#instances tbody[phx-update='stream'] #instance-#{instance.id} > td:last-child",
             "Сайт"
           )

    assert has_element?(lv, "#instance-#{instance.id} > td:first-child a", "Pizza North")

    assert has_element?(
             lv,
             "#server-open-#{instance.id}[href='https://api.example.com/staff'][target='_blank'][rel='noopener noreferrer']"
           )

    assert has_element?(lv, "#client-open-#{instance.id}[href='https://site.example.com/']")
    refute has_element?(lv, "#instances thead th", "Диск")
    refute has_element?(lv, "#instances thead th", "Аптайм 7 дн")

    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    refute has_element?(lv, "#problem-#{instance.id}")
    refute has_element?(lv, "#instances thead th", "Состояние")
  end

  test "owner creates a managed franchise once and recovers the same draft after reconnect", %{
    conn: conn
  } do
    {:ok, node, token} = Bastion.Nodes.create_node("pilot")
    {:ok, _, _} = Bastion.Nodes.register(token, 1)
    {:ok, _} = Bastion.Nodes.update_public_addresses(node, %{"public_ipv4" => "8.8.8.8"})

    :ok =
      Bastion.Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.1.0",
        "metrics" => %{
          "memory" => %{"available_kb" => 262_144},
          "disks" => [%{"free_kb" => 8_388_608}]
        },
        "instances" => [],
        "infrastructure" => %{"ready" => true}
      })

    Req.Test.stub(Bastion.Http, fn req ->
      Req.Test.json(req, %{
        "tag_name" => "v1.25.0",
        "draft" => false,
        "prerelease" => false,
        "published_at" => "2026-11-28T00:00:00Z",
        "assets" => [
          %{
            "name" => "delivest-deploy-1.25.0.tar.gz",
            "digest" => "sha256:" <> String.duplicate("a", 64),
            "browser_download_url" =>
              "https://github.com/ShafranovKirill/delivest/releases/download/v1.25.0/delivest-deploy-1.25.0.tar.gz"
          }
        ]
      })
    end)

    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    refute has_element?(view, "#managed-create-form")
    view |> element("#managed-create-open") |> render_click()
    draft_path = assert_patch(view)
    assert has_element?(view, "#managed-create-form")
    assert has_element?(view, "#managed-create-dialog-title", "Как называется франшиза?")
    view |> form("#managed-create-form", franchise: %{"name" => "Cafe"}) |> render_submit()
    assert has_element?(view, "#managed-create-dialog-title", "Какое короткое имя использовать?")
    view |> form("#managed-create-form", franchise: %{"short_name" => "cafe"}) |> render_submit()
    assert has_element?(view, "#managed-create-dialog-title", "На каком адресе открыть сайт?")
    assert has_element?(view, "#managed-create-addresses dd", "api-cafe.delivest.ru")

    view
    |> form("#managed-create-form", franchise: %{"site_choice" => "subdomain"})
    |> render_submit()

    assert has_element?(
             view,
             "#managed-create-dialog-title",
             "На каком сервере разместить франшизу?"
           )

    assert has_element?(view, "#managed-create-node-#{node.id} dd", "8.0 ГиБ")
    assert has_element?(view, "#managed-create-node-#{node.id} p", "Мало свободной RAM")
    view |> form("#managed-create-form", franchise: %{"node_id" => node.id}) |> render_submit()
    assert has_element?(view, "#managed-create-dialog-title", "Всё верно?")
    assert has_element?(view, "#managed-create-addresses dd", "media-cafe.delivest.ru")

    [token] =
      view
      |> render()
      |> LazyHTML.from_document()
      |> LazyHTML.query("#managed-create-form input[name=draft_token]")
      |> LazyHTML.attribute("value")

    {:ok, reconnected, _} = live(log_in(conn), draft_path)
    assert has_element?(reconnected, "#managed-create-dialog-title", "Как называется франшиза?")
    render_change(reconnected, "create_recover", %{"draft_token" => token})
    assert has_element?(reconnected, "#managed-create-dialog-title", "Всё верно?")
    assert has_element?(reconnected, "#managed-create-addresses dd", "cafe.delivest.ru")

    view |> form("#managed-create-form") |> render_submit()
    {"/instances/" <> id, _flash} = assert_redirect(view)
    reconnected |> form("#managed-create-form") |> render_submit()
    assert_redirect(reconnected, ~p"/instances/#{id}")
    assert {:error, {:redirect, %{to: target}}} = live(log_in(conn), draft_path)
    assert target == ~p"/instances/#{id}"
    assert Enum.map(Instances.list_instances(), & &1.id) == [id]

    {:ok, show, _} = live(log_in(conn), ~p"/instances/#{id}")
    assert has_element?(show, "#instance-active-operation", "Создание франшизы")
    show |> element("#instance-active-operation") |> render_click()
    assert has_element?(show, "#managed-creation")
    assert has_element?(show, "#managed-retry-create")

    assert has_element?(
             show,
             "#managed-cancel-create[data-action-confirm*='DNS-записи останутся']"
           )

    show |> element("#managed-retry-create") |> render_click()
    assert length(Bastion.Nodes.operations_for(id)) == 1
    show |> element("#managed-cancel-create") |> render_click()
    assert has_element?(show, "#managed-creation", "отменена")
    refute has_element?(show, "#managed-retry-create")
    refute has_element?(show, "#managed-cancel-create")
    refute has_element?(show, "#managed-cleanup")
  end

  test "creation wizard validates each answer and confirms discarding a draft", %{conn: conn} do
    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> element("#managed-create-open") |> render_click()

    view |> form("#managed-create-form", franchise: %{"name" => ""}) |> render_submit()
    assert has_element?(view, "#managed-create-error", "Укажите название")

    view |> form("#managed-create-form", franchise: %{"name" => "Cafe"}) |> render_submit()

    view
    |> form("#managed-create-form", franchise: %{"short_name" => "invalid slug"})
    |> render_submit()

    assert has_element?(view, "#managed-create-error", "короткое имя")

    {:ok, _} = Bastion.Domains.create_domain(%{hostname: "api-cafe.delivest.ru"})
    view |> form("#managed-create-form", franchise: %{"short_name" => "cafe"}) |> render_submit()
    assert has_element?(view, "#managed-create-error", "Короткое имя уже занято")

    view |> element("button[phx-click='create_cancel']", "Отмена") |> render_click()
    assert has_element?(view, "#managed-create-cancel-confirm")
    view |> element("button[phx-click='create_keep']") |> render_click()
    refute has_element?(view, "#managed-create-cancel-confirm")
    assert has_element?(view, "#managed-create-dialog-title", "Какое короткое имя использовать?")

    view |> element("button[phx-click='create_cancel']", "Отмена") |> render_click()
    view |> element("button[phx-click='create_discard']") |> render_click()
    refute has_element?(view, "#managed-create-form")
    assert Bastion.Instances.list_instances() == []
  end

  test "creation wizard keeps answers when going back and validates custom domains", %{conn: conn} do
    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> element("#managed-create-open") |> render_click()
    view |> form("#managed-create-form", franchise: %{"name" => "Cafe"}) |> render_submit()
    view |> form("#managed-create-form", franchise: %{"short_name" => "cafe"}) |> render_submit()

    view
    |> form("#managed-create-form", franchise: %{"site_choice" => "custom"})
    |> render_change()

    view
    |> form("#managed-create-form", franchise: %{"dns_mode" => "regru"})
    |> render_change()

    view
    |> form("#managed-create-form",
      franchise: %{
        "site_choice" => "custom",
        "site_hostname" => "shop.example.com",
        "dns_mode" => "regru",
        "zone" => "delivest.ru"
      }
    )
    |> render_submit()

    assert has_element?(view, "#managed-create-error", "Проверьте адрес")

    view
    |> form("#managed-create-form",
      franchise: %{"site_choice" => "custom", "zone" => "example.com"}
    )
    |> render_submit()

    assert has_element?(view, "#managed-create-dialog-title", "На каком сервере")
    assert has_element?(view, "#managed-create-no-server a[href='/nodes']", "Серверы")
    assert has_element?(view, "#managed-create-submit[disabled]")
    view |> element("button[phx-click='create_back']") |> render_click()
    assert has_element?(view, "input[name='franchise[site_hostname]'][value='shop.example.com']")
    assert has_element?(view, "input[name='franchise[zone]'][value='example.com']")

    view
    |> form("#managed-create-form", franchise: %{"dns_mode" => "external"})
    |> render_change()

    refute has_element?(view, "#franchise_zone")
    assert has_element?(view, "#managed-create-addresses dd", "shop.example.com")
    assert has_element?(view, "#managed-create-addresses dd", "api-cafe.delivest.ru")
    assert has_element?(view, "#managed-create-form p", "TXT")
  end

  test "server column distinguishes Agent, creation, missing and active placement", %{conn: conn} do
    legacy = instance_fixture()
    {:ok, node, _} = Bastion.Nodes.create_node("Сервер Восток")

    creating_id = Ecto.UUID.generate()

    {:ok, placement} =
      Bastion.Nodes.prepare_instance(
        node.id,
        creating_id,
        "Новая франшиза",
        %{},
        "new-cafe",
        18081
      )

    placement
    |> Ecto.Changeset.change(state: "reserved")
    |> Bastion.Repo.update!()

    Bastion.Repo.insert!(%Bastion.Nodes.Operation{
      instance_id: creating_id,
      node_id: node.id,
      placement_id: placement.id,
      placement_revision: placement.revision,
      action: "instance_create",
      status: "waiting_external"
    })

    unassigned =
      Bastion.Repo.insert!(%Bastion.Instances.Instance{
        id: Ecto.UUID.generate(),
        name: "Без сервера",
        transport: "node"
      })

    assigned_id = Ecto.UUID.generate()

    {:ok, _placement} =
      Bastion.Nodes.prepare_instance(node.id, assigned_id, "Размещена", %{}, "placed", 18080)

    {:ok, view, _} = live(log_in(conn), ~p"/instances")

    assert has_element?(
             view,
             "#instance-server-#{legacy.id} span[title*='Agent']",
             "Вне управления Bastion"
           )

    assert has_element?(view, "#instance-server-#{creating_id}", "Размещение готовится")
    assert has_element?(view, "#instance-server-#{unassigned.id}", "Сервер не назначен")

    assert has_element?(
             view,
             "#instance-server-#{assigned_id} a[href='/nodes/#{node.id}']",
             "Сервер Восток"
           )
  end

  test "node operation result follows its journal ID across tabs", %{conn: conn} do
    {:ok, node, _} = Bastion.Nodes.create_node("Сервер проверки")
    instance_id = Ecto.UUID.generate()

    {:ok, _placement} =
      Bastion.Nodes.prepare_instance(node.id, instance_id, "Проверка", %{}, "check", 18082)

    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{instance_id}?tab=placement")
    {:ok, operation} = Bastion.Nodes.queue(instance_id, "diagnostics", "operator")

    view |> element("#tab-updates") |> render_click()

    assert {:ok, _} =
             Bastion.Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "error",
               "result" => %{"reason" => "probe failed"}
             })

    view |> element("#tab-placement") |> render_click()
    assert has_element?(view, "#managed-diagnostics", "Диагностика")
    view |> element("#detail-#{operation.id}") |> render_click()
    assert has_element?(view, "#technical-detail-#{operation.id}", "probe failed")

    other_id = Ecto.UUID.generate()
    {:ok, _} = Bastion.Nodes.prepare_instance(node.id, other_id, "Другая", %{}, "other", 18083)

    {:ok, other_view, _} =
      live(log_in(conn), ~p"/instances/#{other_id}?tab=history&operation=#{operation.id}")

    refute has_element?(other_view, "#technical-detail-#{operation.id}")
  end

  test "opens an agent journal result outside the recent command list", %{conn: conn} do
    instance = instance_fixture()
    other = instance_fixture()
    old_at = DateTime.utc_now() |> DateTime.add(-86_400, :second) |> DateTime.truncate(:second)

    old =
      Bastion.Repo.insert!(%Bastion.Instances.Command{
        instance_id: instance.id,
        action: "logs",
        status: "ok",
        requested_by: "operator",
        output: "old journal result",
        inserted_at: old_at,
        updated_at: old_at
      })

    for _ <- 1..21 do
      Bastion.Repo.insert!(%Bastion.Instances.Command{
        instance_id: instance.id,
        action: "status",
        status: "ok",
        requested_by: "operator"
      })
    end

    refute Enum.any?(Instances.list_commands(instance.id), &(&1.id == old.id))

    {:ok, view, _} =
      live(log_in(conn), ~p"/instances/#{instance.id}?tab=history&operation=#{old.id}")

    assert has_element?(view, "#technical-detail-#{old.id}", "old journal result")

    {:ok, other_view, _} =
      live(log_in(conn), ~p"/instances/#{other.id}?tab=history&operation=#{old.id}")

    refute has_element?(other_view, "#technical-detail-#{old.id}")
  end

  test "owner confirms a prepared browser route and starts primary switch", %{conn: conn} do
    Application.put_env(:bastion, :domain_dns_resolver, Bastion.TestDomainDNS)
    Application.put_env(:bastion, :test_domain_addresses, {:ok, ["8.8.8.8"]})

    on_exit(fn ->
      Application.delete_env(:bastion, :domain_dns_resolver)
      Application.delete_env(:bastion, :test_domain_addresses)
    end)

    {:ok, node, token} = Bastion.Nodes.create_node("pilot")
    {:ok, _, _} = Bastion.Nodes.register(token, 1)
    {:ok, _} = Bastion.Nodes.update_public_addresses(node, %{"public_ipv4" => "8.8.8.8"})
    id = Ecto.UUID.generate()

    {:ok, placement} =
      Bastion.Nodes.prepare_instance(
        node.id,
        id,
        "Cafe",
        %{"site" => "old.example.org"},
        "delivest-cafe",
        20_000
      )

    {:ok, old_domain} =
      Bastion.Domains.create_domain(%{"hostname" => "old.example.org", "dns_mode" => "external"})

    {:ok, old} = Bastion.Domains.reserve(old_domain.id, id, "site", true)

    {:ok, new_domain} =
      Bastion.Domains.create_domain(%{"hostname" => "new.example.org", "dns_mode" => "external"})

    {:ok, new} = Bastion.Domains.reserve(new_domain.id, id, "site", false)

    prepare =
      %Bastion.Nodes.Operation{
        node_id: node.id,
        instance_id: id,
        placement_id: placement.id,
        placement_revision: placement.revision
      }
      |> Bastion.Nodes.Operation.changeset(%{
        action: "domain_prepare",
        status: "ok",
        args: %{"binding_id" => new.id},
        requested_by: "admin"
      })
      |> Bastion.Repo.insert!()

    old |> Ecto.Changeset.change(state: "connected") |> Bastion.Repo.update!()

    new
    |> Ecto.Changeset.change(
      state: "connected",
      observed_records: %{"prepare_operation_id" => prepare.id}
    )
    |> Bastion.Repo.update!()

    Req.Test.stub(Bastion.Http, fn request ->
      request
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", new.id)
      |> Plug.Conn.send_resp(200, "site")
    end)

    {:ok, view, _} = live(log_in(conn), ~p"/instances/#{id}?tab=settings")
    assert has_element?(view, "#binding-#{new.id} [phx-click=managed_confirm_browser]")
    refute has_element?(view, "#binding-#{new.id} [phx-click=managed_activate_domain]")
    view |> element("#binding-#{new.id} [phx-click=managed_confirm_browser]") |> render_click()
    assert has_element?(view, "#binding-#{new.id} [phx-click=managed_activate_domain]")
    view |> element("#binding-#{new.id} [phx-click=managed_activate_domain]") |> render_click()
    assert [operation | _] = Bastion.Nodes.operations_for(id)
    assert operation.action == "domain_activate"
    assert operation.args["previous_binding_id"] == old.id
    assert operation.args["binding_id"] == new.id

    operation |> Ecto.Changeset.change(status: "error") |> Bastion.Repo.update!()

    %Bastion.Nodes.Operation{
      node_id: node.id,
      instance_id: id,
      placement_id: placement.id,
      placement_revision: placement.revision
    }
    |> Bastion.Nodes.Operation.changeset(%{
      action: "domain_rollback",
      status: "error",
      args: operation.args,
      requested_by: "system"
    })
    |> Bastion.Repo.insert!()

    {:ok, retry_view, _} = live(log_in(conn), ~p"/instances/#{id}?tab=settings")
    assert has_element?(retry_view, "#managed-retry-rollback")
    retry_view |> element("#managed-retry-rollback") |> render_click()
    assert hd(Bastion.Nodes.operations_for(id)).action == "domain_rollback"
    assert hd(Bastion.Nodes.operations_for(id)).status == "pending"
  end

  test "opens validated server and client URLs and mutes unsafe hosts", %{conn: conn} do
    good =
      instance_fixture(%{
        info: %{
          "hosts" => %{
            "api" => "http://localhost:4000/api",
            "site" => "http://localhost:3000/shop"
          }
        }
      })

    unsafe =
      instance_fixture(%{
        info: %{
          "hosts" => %{
            "api" => "javascript:alert(1)",
            "site" => "https://user:secret@example.com"
          }
        }
      })

    blank = instance_fixture(%{info: %{"hosts" => %{"api" => nil, "site" => ""}}})

    malformed =
      instance_fixture(%{
        info: %{
          "hosts" => %{"api" => "https://example.com:bad", "site" => "https://example.com:999999"}
        }
      })

    {:ok, list, _} = live(log_in(conn), ~p"/instances")
    assert has_element?(list, "#server-open-#{good.id}[href='http://localhost:4000/staff']")
    assert has_element?(list, "#client-open-#{good.id}[href='http://localhost:3000/shop']")
    assert has_element?(list, "span#server-open-#{unsafe.id}", "Нет админки")
    assert has_element?(list, "span#client-open-#{unsafe.id}", "Нет сайта")
    assert has_element?(list, "span#server-open-#{blank.id}", "Нет админки")
    assert has_element?(list, "span#client-open-#{blank.id}", "Нет сайта")
    assert has_element?(list, "span#server-open-#{malformed.id}", "Нет админки")
    assert has_element?(list, "span#client-open-#{malformed.id}", "Нет сайта")

    {:ok, detail, _} = live(log_in(build_conn()), ~p"/instances/#{unsafe.id}")
    assert has_element?(detail, "span#detail-server-open", "Нет админки")
    assert has_element?(detail, "span#detail-client-open", "Нет сайта")
  end

  test "problematic instances come first without showing problem details in the list", %{
    conn: conn
  } do
    healthy = instance_fixture(%{info: %{"name" => "Healthy"}})
    broken = instance_fixture(%{info: %{"name" => "Broken"}})
    {:ok, _} = Instances.record_heartbeat(healthy.id, healthy_status())

    failing =
      put_in(healthy_status(), ["checks", "api"], %{"ok" => false, "error" => "secret failure"})

    {:ok, _} = Instances.record_heartbeat(broken.id, failing)

    {:ok, list, _} = live(log_in(conn), ~p"/instances")
    assert has_element?(list, "#instances tbody tr:first-child[id='instance-#{broken.id}']")
    assert has_element?(list, "#problem-#{broken.id}", "Ошибки")
    refute has_element?(list, "#instance-#{broken.id}", "secret failure")
  end

  test "sends commands to an online agent", %{conn: conn} do
    manifest = release_fixture()
    release_fixture("9.9.9")
    stub_latest("1.2.3")
    instance = instance_fixture(%{info: %{"capabilities" => ["release_manifest_v1"]}})
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=updates")
    render_async(lv)
    refute has_element?(lv, "#containers")
    refute has_element?(lv, "#tab-state-panel")
    refute has_element?(lv, "#instance-start")
    refute has_element?(lv, "#instance-restart")

    assert has_element?(lv, "#instance-update[data-action-confirm]")
    render_submit(lv, "install_release", %{"release" => %{"version" => "9.9.9"}})
    assert_receive {:agent_got, "update", %{"release" => ^manifest}}
    assert_patch(lv, ~p"/instances/#{instance.id}/logs")
    assert has_element?(lv, "[id^=command-]", "Обновление")

    [command] = Instances.list_commands(instance.id)
    lv |> element("#tab-settings") |> render_click()
    Instances.command_finished(instance.id, command.id, true, "all good")
    lv |> element("#tab-logs") |> render_click()
    refute render(lv) =~ "all good"
    lv |> element("#detail-#{command.id}") |> render_click()
    assert has_element?(lv, "#technical-detail-#{command.id}", "all good")
    render_click(lv, "close_technical_detail")
    refute has_element?(lv, "#technical-detail-#{command.id}")
  end

  test "installed current release cannot be installed again", %{conn: conn} do
    manifest = release_fixture()
    stub_latest("1.2.3")
    instance = instance_fixture(%{info: %{"capabilities" => ["release_manifest_v1"]}})

    status =
      Map.put(healthy_status(), "rollback", %{
        "current" => %{"version" => "1.2.3", "digest" => manifest["images"]}
      })

    {:ok, _} = Instances.record_heartbeat(instance.id, status)
    bring_online(instance)

    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=updates")
    render_async(lv)
    assert has_element?(lv, "#instance-update[disabled]")
    assert has_element?(lv, "#release-current")
    render_submit(lv, "install_release", %{})
    refute_receive {:agent_got, "update", _}
  end

  test "older agent shows upgrade requirement and cannot install a version", %{conn: conn} do
    instance = instance_fixture()
    bring_online(instance)

    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=updates")
    assert has_element?(lv, "#agent-upgrade-required")
    assert has_element?(lv, "#instance-update[disabled]")
    lv |> element("#tab-settings") |> render_click()
    assert has_element?(lv, "#agent-update")
  end

  test "a capable agent update submits the latest release", %{conn: conn} do
    manifest = release_fixture("2.1.0")
    stub_latest("2.1.0")
    instance = instance_fixture(%{info: %{"capabilities" => ["release_manifest_v1"]}})
    bring_online(instance)

    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=settings")
    render_async(lv)
    assert has_element?(lv, "#agent-release-form #agent-update")
    lv |> element("#agent-release-form") |> render_submit()
    assert_receive {:agent_got, "agent_update", %{"release" => ^manifest}}
  end

  test "a site updated by the agent can be rolled back", %{conn: conn} do
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}")
    refute has_element?(lv, "#rollback")

    status = Map.put(healthy_status(), "rollback", %{"at" => "2026-10-23T10:00:00Z"})
    {:ok, _} = Instances.record_heartbeat(instance.id, status)

    lv |> element("#tab-history") |> render_click()
    refute has_element?(lv, "#rollback")
  end

  test "an undated rollback does not break the instance page", %{conn: conn} do
    instance = instance_fixture()
    status = Map.put(healthy_status(), "rollback", %{"at" => nil, "previous" => %{}})
    {:ok, _} = Instances.record_heartbeat(instance.id, status)
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=history")
    refute has_element?(lv, "#rollback")
  end

  test "orders, errors, the database and site alerts are shown", %{conn: conn} do
    instance = instance_fixture()

    status =
      Map.merge(healthy_status(), %{
        "orders" => %{"last_hour" => 0, "usual" => 9},
        "errors" => %{
          "last_5m" => 30,
          "last_hour" => 41,
          "latest" => [%{"message" => "boom", "inserted_at" => "2026-10-23T10:00:00.123"}]
        },
        "database" => %{"size_bytes" => 5_242_880},
        "env" => %{"missing" => ["NEW_KEY"]}
      })

    previous = Instances.get_instance(instance.id)
    {:ok, _} = Instances.record_heartbeat(instance.id, status)
    Bastion.SiteAlerts.check(previous, status)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}")
    refute has_element?(lv, "#app-stats")
    refute has_element?(lv, "#latest-errors")
    lv |> element("#tab-state") |> render_click()
    assert has_element?(lv, "#app-stats", "5.0 МБ")
    assert has_element?(lv, "#tab-state-panel > #uptime")
    assert has_element?(lv, "#tab-state-panel > #load")

    lv |> element("#tab-logs") |> render_click()
    assert has_element?(lv, "#technical-details:not([open]) #checks")

    lv |> element("#tab-errors") |> render_click()
    assert has_element?(lv, "#latest-errors", "boom")
    assert has_element?(lv, "#site-alert-orders")
    assert has_element?(lv, "#site-alert-errors")

    lv |> element("#tab-settings") |> render_click()
    assert has_element?(lv, "#env-missing", "NEW_KEY")

    {:ok, index, _html} = live(log_in(build_conn()), ~p"/instances")
    assert has_element?(index, "#instance-#{instance.id}", "Предупреждения")
    refute has_element?(index, "#instance-#{instance.id}", "Нет заказов")
  end

  test "the agent updates itself from the settings tab", %{conn: conn} do
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=settings")
    lv |> element("#agent-update") |> render_click()
    assert_receive {:agent_got, "agent_update", %{}}
  end

  test "maintenance starts and finishes from the instance page", %{conn: conn} do
    instance = instance_fixture()
    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}")
    refute has_element?(lv, "#instance-stop")
    lv |> element("#tab-settings") |> render_click()
    refute has_element?(lv, "#maintenance-form")

    lv |> element("#maintenance-open") |> render_click()
    assert has_element?(lv, "#maintenance-form select", "30 минут")
    lv |> form("#maintenance-form", %{"minutes" => "15"}) |> render_submit()
    assert has_element?(lv, "#maintenance-active", "Обслуживание до")
    refute has_element?(lv, "#maintenance-form")

    lv |> element("#maintenance-finish") |> render_click()
    refute has_element?(lv, "#maintenance-active")
    lv |> element("#tab-history") |> render_click()
    assert has_element?(lv, "#maintenance-history [id^=maintenance-window-]")

    lv |> element("#tab-settings") |> render_click()
    assert has_element?(lv, "#agent-actions-menu-items #instance-stop")
    assert has_element?(lv, "#instance-management #instance-restart")
  end

  test "offers start only when the site or its app container is stopped", %{conn: conn} do
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    bring_online(instance)

    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=settings")
    refute has_element?(lv, "#instance-start")

    stopped = put_in(healthy_status(), ["containers", Access.at(0), "state"], "exited")
    {:ok, _} = Instances.record_heartbeat(instance.id, stopped)
    assert has_element?(lv, "#instance-start")
  end

  test "shows the latest completed update and restore in the detail history", %{conn: conn} do
    instance = instance_fixture()
    now = DateTime.utc_now(:second)

    for action <- ["update", "restore"] do
      Bastion.Repo.insert!(%Bastion.Instances.Command{
        instance_id: instance.id,
        action: action,
        status: "ok",
        finished_at: now
      })
    end

    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}")
    timestamp = Calendar.strftime(now, "%d.%m.%Y %H:%M:%S UTC")

    refute has_element?(lv, "#recent-operations")
    refute has_element?(lv, "#tab-settings-panel")

    lv |> element("#tab-history") |> render_click()

    assert has_element?(
             lv,
             "#tab-history-panel",
             "Восстановление бэкапа через Bastion: #{timestamp}"
           )
  end

  test "the list keeps actions inside each franchise and shows a completed image check", %{
    conn: conn
  } do
    instance_fixture()
    {:ok, lv, _html} = live(log_in(conn), ~p"/instances")
    refute has_element?(lv, "#rollout-start")
    refute has_element?(lv, "#instances thead th", "Действия")
    lv |> element("#check-images") |> render_click()
    render_async(lv)
    assert has_element?(lv, "#image-check-result", "Проверено образов: 0. Ошибок: 0.")
    refute has_element?(lv, "#check-images[disabled]")
  end

  test "logs request picks a service and tail", %{conn: conn} do
    instance = instance_fixture()
    {:ok, _} = Instances.record_heartbeat(instance.id, healthy_status())
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}/logs")

    lv |> form("#logs-form", %{"service" => "server", "tail" => "50"}) |> render_submit()
    assert_receive {:agent_got, "logs", %{"service" => "server", "tail" => "50"}}
  end

  test "reads the .env and saves the edited one", %{conn: conn} do
    instance = instance_fixture()
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=settings")
    refute has_element?(lv, "#env-editor")
    assert has_element?(lv, "#env-form[hidden] textarea", "")

    lv |> element("#env-load") |> render_click()
    assert_receive {:agent_got, "env_read", %{}}

    [command] = Instances.list_commands(instance.id)
    Instances.command_finished(instance.id, command.id, true, "PHX_HOST=a.example.com\n")

    assert has_element?(lv, "#env-form textarea", "PHX_HOST=a.example.com")
    refute render(lv) =~ "<pre"

    lv |> form("#env-form", %{"content" => "PHX_HOST=b.example.com\n"}) |> render_change()
    render_click(lv, "close_env")
    refute has_element?(lv, "#env-editor")
    refute render(lv) =~ "PHX_HOST=b.example.com"
    lv |> element("#env-load") |> render_click()
    assert has_element?(lv, "#env-editor textarea", "PHX_HOST=b.example.com")

    lv |> form("#env-form", %{"content" => "PHX_HOST=b.example.com\n"}) |> render_submit()
    assert_receive {:agent_got, "env_write", %{"content" => "PHX_HOST=b.example.com\n"}}
  end

  test "keeps an environment draft across tabs and recovers it after reconnect", %{conn: conn} do
    instance = instance_fixture()
    bring_online(instance)
    path = ~p"/instances/#{instance.id}?tab=settings"

    {:ok, lv, _} = live(log_in(conn), path)
    lv |> element("#env-load") |> render_click()
    assert_receive {:agent_got, "env_read", %{}}

    [command] = Instances.list_commands(instance.id)
    Instances.command_finished(instance.id, command.id, true, "PHX_HOST=initial.example.com\n")
    assert has_element?(lv, "#env-editor textarea", "PHX_HOST=initial.example.com")

    draft = "PHX_HOST=draft.example.com\n"
    lv |> form("#env-form", %{"content" => draft}) |> render_change()
    lv |> element("#tab-updates") |> render_click()
    lv |> element("#tab-settings") |> render_click()
    assert has_element?(lv, "#env-editor textarea", "PHX_HOST=draft.example.com")

    {:ok, reconnected, _} = live(log_in(conn), path)
    render_change(reconnected, "recover_env", %{"env_open" => "true", "content" => draft})
    assert has_element?(reconnected, "#env-editor textarea", "PHX_HOST=draft.example.com")
  end

  test "offline agents get no commands and can be removed", %{conn: conn} do
    instance = instance_fixture()
    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=updates")

    assert has_element?(lv, "#instance-update[disabled]")

    lv |> element("#tab-settings") |> render_click()
    lv |> element("#delete-instance") |> render_click()
    assert_redirect(lv, ~p"/instances")
    assert Instances.list_instances() == []
  end

  test "backups are made and restored from the instance page", %{conn: conn} do
    Req.Test.stub(Bastion.Http, &Plug.Conn.send_resp(&1, 200, ""))
    instance = instance_fixture(%{info: %{"name" => "Pizza Backup"}})

    {:ok, done} =
      Bastion.Repo.insert(%Bastion.Backups.Backup{
        instance_id: instance.id,
        instance_name: instance.name,
        key: "x.dump",
        status: "ok",
        size: 2_097_152
      })

    bring_online(instance)
    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=backups")

    assert has_element?(lv, "#backup-#{done.id} button[data-action-confirm]", "Восстановить")
    lv |> element("#backup-#{done.id} button", "Восстановить") |> render_click()
    assert_receive {:agent_got, "restore", %{"backup_id" => backup_id}}
    assert backup_id == done.id

    [command] = Instances.list_commands(instance.id)
    Instances.command_finished(instance.id, command.id, true, "restored")
    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=backups")

    assert has_element?(lv, "#backup-now[data-action-confirm]")
    lv |> element("#backup-now") |> render_click()
    assert_receive {:agent_got, "backup", %{"upload_url" => _}}
    assert has_element?(lv, "#backup-list .bs-badge", "идёт")
  end

  test "a dump file can be uploaded and restored", %{conn: conn} do
    Req.Test.stub(Bastion.Http, &Plug.Conn.send_resp(&1, 200, ""))
    instance = instance_fixture(%{info: %{"name" => "Pizza Upload"}})
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=backups")

    dump =
      file_input(lv, "#restore-file", :dump, [
        %{name: "prod.dump", content: "PGDMP-file", type: "application/octet-stream"}
      ])

    render_upload(dump, "prod.dump")
    lv |> form("#restore-file") |> render_submit()

    assert_receive {:agent_got, "restore", %{"backup_id" => backup_id}}
    assert %{instance_id: id, status: "ok"} = Bastion.Backups.get(backup_id)
    assert id == instance.id
  end

  test "a file that is not a dump is refused", %{conn: conn} do
    instance = instance_fixture()
    bring_online(instance)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=backups")

    dump = file_input(lv, "#restore-file", :dump, [%{name: "notes.txt", content: "hello"}])
    render_upload(dump, "notes.txt")

    assert lv |> form("#restore-file") |> render_submit() =~ "Файл не принят"
    refute_receive {:agent_got, "restore", _}
  end

  test "the load of the host is shown with charts for a period", %{conn: conn} do
    instance = instance_fixture()
    now = DateTime.utc_now(:second)

    for minutes <- [3, 2, 1] do
      Bastion.Metrics.record(
        instance.id,
        healthy_status()["metrics"],
        DateTime.add(now, -minutes * 60)
      )
    end

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}?tab=state")

    assert has_element?(lv, "#load-now", "13%")
    assert has_element?(lv, "#load-now", "4 ядер")
    assert has_element?(lv, "#load-cpu polyline")
    assert has_element?(lv, "#load-memory", "в среднем 25%")

    lv |> element("button[phx-value-period=month]") |> render_click()
    assert has_element?(lv, "button[aria-pressed='true'][phx-value-period=month]")
    assert has_element?(lv, "#load-cpu polyline")
  end

  test "orders that did not reach the crm are shown on the pages", %{conn: conn} do
    instance = instance_fixture(%{info: %{"name" => "Pizza CRM"}})

    status =
      Map.put(healthy_status(), "crm", [
        %{
          "id" => "o1",
          "number" => "A017",
          "branch" => "Центр",
          "status" => "failed",
          "error" => "timeout",
          "attempts" => 7,
          "inserted_at" => "2026-10-22T07:26:43"
        }
      ])

    {:ok, _} = Instances.record_heartbeat(instance.id, status)

    {:ok, lv, _html} = live(log_in(conn), ~p"/instances/#{instance.id}")
    refute has_element?(lv, "#crm-order-o1")
    assert has_element?(lv, "#franchise-problem-summary", "Проблемы · 1")

    lv |> element("#tab-errors") |> render_click()
    assert has_element?(lv, "#crm-order-o1", "A017")
    assert has_element?(lv, "#crm-order-o1", "Не ушёл")

    {:ok, list, _html} = live(log_in(conn), ~p"/instances")
    refute has_element?(list, "#instance-#{instance.id}", "CRM: 1")

    lv |> element("#crm-order-o1 button", "Убрал") |> render_click()
    refute has_element?(lv, "#crm-order-o1")
    assert has_element?(lv, "#tab-errors-panel", "Ошибок нет")

    {:ok, list, _html} = live(log_in(conn), ~p"/instances")
    refute has_element?(list, "#instance-#{instance.id}", "CRM:")
  end

  test "client details and encrypted credentials persist without exposing the password", %{
    conn: conn
  } do
    instance = instance_fixture()
    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}")
    refute has_element?(lv, "#tab-settings-panel")
    refute has_element?(lv, "#instance-actions #instance-backup")
    refute has_element?(lv, "#instance-actions #maintenance-open")
    lv |> element("#edit-client") |> render_click()
    due_on = Date.add(Bastion.PaymentReminderWorker.today(), 5)

    lv
    |> form("#client-form",
      client: %{
        contact_phone: "+7 900 123-45-67",
        social_links: "https://t.me/client",
        payment_due_on: Date.to_iso8601(due_on),
        admin_login: "owner",
        admin_password: "private-pass-123"
      }
    )
    |> render_submit()

    assert has_element?(lv, "#client-contact", "+7 900 123-45-67")
    assert has_element?(lv, "#client-contact a[href='https://t.me/client']")
    assert has_element?(lv, "#saved-password", "••••••••")
    refute has_element?(lv, "#admin-credentials", "private-pass-123")
    stored = Instances.get_instance(instance.id)
    assert stored.admin_password_encrypted != "private-pass-123"
    assert stored.admin_password == nil

    assert {:ok, "private-pass-123"} =
             Bastion.Credentials.decrypt(stored.admin_password_encrypted)

    lv |> element("#toggle-password") |> render_click()
    assert has_element?(lv, "#saved-password", "private-pass-123")
    lv |> element("#toggle-password") |> render_click()
    refute has_element?(lv, "#saved-password", "private-pass-123")
    lv |> element("#edit-client") |> render_click()

    lv
    |> form("#client-form", client: %{contact_phone: "+7 900 999-99-99", admin_password: ""})
    |> render_submit()

    assert Instances.get_instance(instance.id).admin_password_encrypted ==
             stored.admin_password_encrypted

    {:ok, list, _} = live(log_in(build_conn()), ~p"/instances")

    refute has_element?(list, "#subscription-#{instance.id}")
    refute has_element?(list, "#instances th", "Подписка")

    assert has_element?(
             lv,
             "#client-card #client-payment",
             Calendar.strftime(due_on, "%d.%m.%Y")
           )
  end

  test "invalid contacts and dates cannot replace saved client data", %{conn: conn} do
    instance = instance_fixture()
    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}")
    lv |> element("#edit-client") |> render_click()

    lv
    |> form("#client-form",
      client: %{
        social_links: "javascript:alert(1)",
        payment_due_on: "bad-date",
        admin_password: "do-not-echo"
      }
    )
    |> render_submit()

    assert has_element?(lv, "#client-form")
    refute has_element?(lv, "#client-form input[value='do-not-echo']")
    assert Instances.get_instance(instance.id).social_links == nil
    assert Instances.get_instance(instance.id).admin_password_encrypted == nil
  end

  test "versions show the installed release and available update in the list", %{conn: conn} do
    instance = instance_fixture()
    image = "ghcr.io/test/ui-version:latest"
    Bastion.Images.put(image, "new", "2.0.0")

    status =
      put_in(healthy_status(), ["containers"], [
        %{
          "service" => "server",
          "state" => "running",
          "revision" => "old",
          "image" => image,
          "version" => "1.0.0"
        }
      ])

    Instances.record_heartbeat(instance.id, status)
    {:ok, lv, _} = live(log_in(conn), ~p"/instances")
    assert has_element?(lv, "#version-#{instance.id}", "1.0.0")
    assert has_element?(lv, "#version-#{instance.id}", "2.0.0")
    assert has_element?(lv, "#version-#{instance.id}", "Доступна 2.0.0")
    refute has_element?(lv, "#version-#{instance.id}", "Сервер")
    refute has_element?(lv, "#version-#{instance.id}", "Клиент")
  end

  test "external site failures are visible even when the agent has no fresh data", %{conn: conn} do
    instance = instance_fixture()
    Instances.record_heartbeat(instance.id, healthy_status())

    instance =
      instance
      |> Ecto.Changeset.change(
        last_seen_at: DateTime.add(DateTime.utc_now() |> DateTime.truncate(:second), -300)
      )
      |> Bastion.Repo.update!()

    {:ok, lv, _} = live(log_in(conn), ~p"/instances")

    Instances.update_checks(
      instance,
      %{"site" => %{"ok" => false, "error" => "timeout"}},
      :offline
    )

    assert has_element?(lv, "#overview-site-#{instance.id} [data-tone='error']", "Недоступен")
    refute has_element?(lv, "#instance-#{instance.id}", "timeout")

    Instances.update_checks(instance, %{"site" => %{"ok" => true, "status" => 200}}, :ok)
    refute has_element?(lv, "#overview-site-#{instance.id} [data-tone='error']")
    assert has_element?(lv, "#problem-#{instance.id}", "Нет свежих данных")
  end

  test "an API failure does not label the responding public site unavailable", %{conn: conn} do
    instance = instance_fixture()
    Instances.record_heartbeat(instance.id, healthy_status())

    Instances.update_checks(
      instance,
      %{"site" => %{"ok" => true}, "api" => %{"ok" => false}},
      :down
    )

    {:ok, lv, _} = live(log_in(conn), ~p"/instances")
    refute has_element?(lv, "#problem-#{instance.id}", "Недоступен")
    assert has_element?(lv, "#problem-#{instance.id}", "Ошибки")
  end

  test "direct filtered list does not stream the unfiltered rows first", %{conn: conn} do
    match = instance_fixture(%{info: %{"name" => "Pizza North"}})
    other = instance_fixture(%{info: %{"name" => "Pizza South"}})
    {:ok, view, _} = live(log_in(conn), ~p"/instances?#{%{q: "North"}}")
    assert has_element?(view, "#instance-#{match.id}")
    refute has_element?(view, "#instance-#{other.id}")

    view |> form("#instance-search", search: "absent") |> render_change()
    assert has_element?(view, "#instances[hidden]")
    assert has_element?(view, "#instances-empty", "не найдены")
    refute has_element?(view, "#instance-#{match.id}")

    view |> form("#instance-search", search: "") |> render_change()
    refute has_element?(view, "#instances[hidden]")
    assert has_element?(view, "#instance-#{match.id}")
    assert has_element?(view, "#instance-#{other.id}")
  end

  test "detail tabs preserve the search and render only the selected panel", %{conn: conn} do
    instance = instance_fixture()
    params = %{q: instance.name}
    {:ok, lv, _} = live(log_in(conn), ~p"/instances/#{instance.id}?#{params}")
    assert has_element?(lv, "#tab-client[aria-current='page']")
    assert has_element?(lv, "#client-card")
    refute has_element?(lv, "#tab-errors-panel")

    lv |> element("#tab-errors") |> render_click()
    assert_patch(lv, ~p"/instances/#{instance.id}/errors?#{params}")
    assert has_element?(lv, "#tab-errors[aria-current='page']")
    assert has_element?(lv, "#tab-errors-panel")
    refute has_element?(lv, "#client-card")

    Instances.record_heartbeat(instance.id, healthy_status())
    assert has_element?(lv, "#tab-errors[aria-current='page']")

    lv |> element("#tab-client") |> render_click()
    assert has_element?(lv, "#client-card")
    refute has_element?(lv, "#tab-errors-panel")
    assert has_element?(lv, "a[href='#{~p"/instances?#{params}"}']", "Франшизы")
  end
end
