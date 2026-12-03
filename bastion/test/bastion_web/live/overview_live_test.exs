defmodule BastionWeb.OverviewLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Bastion.{ManagedCatalog, Repo}
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.{Node, Placement}

  test "shows all franchises with public health, installed releases and safe links", %{conn: conn} do
    previous_catalog = ManagedCatalog.latest()
    on_exit(fn -> ManagedCatalog.put(previous_catalog) end)
    :ok = ManagedCatalog.put({:ok, %{version: "1.25.0"}})

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    node = Repo.insert!(%Node{name: "Disconnected node", install_status: "ready"})

    healthy = franchise("Current managed", "node", now, true)
    failed = franchise("Failed managed", "node", now, false)
    stale = franchise("Stale managed", "node", DateTime.add(now, -300, :second), true)
    legacy = franchise("Legacy without placement", "agent", now, true)

    for {instance, version, port} <- [{healthy, "1.25.0", 18081}, {failed, "1.24.0", 18082}] do
      Repo.insert!(%Placement{
        instance_id: instance.id,
        node_id: node.id,
        project_name: "fixture-#{port}",
        gateway_port: port,
        revision: 1,
        state: "active",
        observed_release: version
      })
    end

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#sidebar-nav-overview[aria-current=page]")
    assert has_element?(view, "#staff-header h1", "Обзор")
    refute has_element?(view, "main h1")
    refute has_element?(view, "#staff-header [data-phx-theme], #staff-header #push-toggle")
    assert has_element?(view, ".staff-sidebar-footer [data-phx-theme=dark]")
    assert has_element?(view, ".staff-sidebar-footer #push-toggle")
    assert has_element?(view, "table#overview-servers-table")
    refute has_element?(view, "#overview-notices")
    assert has_element?(view, "#overview-site-#{healthy.id}", "Работает")
    assert has_element?(view, "#overview-site-#{failed.id}", "Недоступен")
    assert has_element?(view, "#overview-site-#{stale.id}", "Нет свежих данных")
    assert has_element?(view, "#overview-site-#{legacy.id}", "Работает")
    assert has_element?(view, "#overview-version-#{healthy.id}", "Актуальна")
    assert has_element?(view, "#overview-version-#{failed.id}", "Доступна 1.25.0")

    assert has_element?(
             view,
             "#overview-admin-#{failed.id}[href='https://admin.example.test/staff'][target=_blank]"
           )

    assert has_element?(
             view,
             "#overview-site-link-#{failed.id}[href='https://site.example.test/'][target=_blank]"
           )

    assert has_element?(view, "span#overview-admin-#{legacy.id}[title='Адрес ещё не задан']")
    assert has_element?(view, "#overview-node-#{node.id}", "Ещё не подключался")

    {:ok, instances, _html} = live(conn, ~p"/instances")
    assert has_element?(instances, "#sidebar-nav-franchises[aria-current=page]")
    assert has_element?(instances, "#version-#{failed.id}", "Доступна 1.25.0")

    failed
    |> Ecto.Changeset.change(external: %{"site" => %{"ok" => true}})
    |> Repo.update!()

    send(view.pid, {:instance_updated, failed})
    assert has_element?(view, "#overview-site-#{failed.id}", "Работает")
  end

  defp franchise(name, transport, checked_at, reachable?) do
    hosts =
      if transport == "node",
        do: %{"api" => "admin.example.test", "site" => "site.example.test"},
        else: %{"site" => "legacy.example.test"}

    Repo.insert!(%Instance{
      id: Ecto.UUID.generate(),
      name: name,
      transport: transport,
      hosts: hosts,
      checked_at: checked_at,
      external: %{"site" => %{"ok" => reachable?}}
    })
  end
end
