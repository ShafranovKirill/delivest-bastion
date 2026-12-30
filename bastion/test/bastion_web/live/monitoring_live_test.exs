defmodule BastionWeb.MonitoringLiveTest do
  use BastionWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Bastion.{Repo, Inventory, Monitoring, Checks.Minute, Nodes}

  test "scheduler gaps are paged separately from individual failures", %{conn: conn} do
    Repo.insert_all(
      "check_cycles",
      for(
        k <- 1..21,
        do: %{minute: NaiveDateTime.add(~N[2026-12-29 12:00:00], -60 * k), state: "missed"}
      )
    )

    {:ok, v, _} =
      live(init_test_session(conn, %{"admin" => "admin"}), "/monitoring/checks?state=cycles")

    assert has_element?(v, "[data-pagination]", "Всего 21")
    v |> element("a[aria-label='Следующая страница']") |> render_click()
    assert render(v) =~ "11:39 UTC"
  end

  test "alert survives authentication and links back to a filtered journal", %{conn: conn} do
    Repo.transaction(fn ->
      Monitoring.warning("scheduler", "Bastion", "Пропущен цикл", DateTime.utc_now())
    end)

    i = Repo.one!(Monitoring.Incident)
    path = "/monitoring/incidents/#{i.id}"
    denied = get(conn, path)
    assert redirected_to(denied) == "/login"
    login = post(recycle(denied), "/login", session: %{login: "admin", password: "secret"})
    assert redirected_to(login) == path
    {:ok, detail, _} = live(recycle(login), path)
    assert has_element?(detail, "#incident-events", "Пропущен цикл")
    assert has_element?(detail, "a[href='/monitoring/incidents']", "Инциденты")
    admin = init_test_session(conn, %{"admin" => "admin"})
    {:ok, list, _} = live(admin, "/monitoring/incidents?state=open")
    assert has_element?(list, "#monitor-list a", "Bastion")

    assert {:error, {:live_redirect, %{to: to}}} =
             list |> element("#monitor-list a") |> render_click()

    {:ok, card, _} = live(admin, to)
    assert has_element?(card, "a[href*='state=open']", "Инциденты")
  end

  test "protected journals, settings and independent sections", %{conn: conn} do
    {[n, _], [i, _, _], a} = Inventory.fleet()
    admin = init_test_session(conn, %{"admin" => "admin"})

    for path <-
          ~w(/settings/notifications /settings/monitoring /monitoring /monitoring/checks /monitoring/incidents) do
      assert redirected_to(get(conn, path)) == "/login"
      {:ok, _, _} = live(admin, path)
    end

    for section <- ~w(metrics placements settings history) do
      {:ok, v, _} = live(admin, "/nodes/#{n.id}/#{section}")

      assert has_element?(
               v,
               "nav[aria-label='Разделы ноды'] a[aria-current=page][href$='/#{section}']"
             )

      if section == "metrics", do: refute(has_element?(v, "#node-actions"))
    end

    for section <- ~w(client state errors updates backups history settings placement logs) do
      id = if section == "logs", do: a.id, else: i.id
      {:ok, v, _} = live(admin, "/instances/#{id}/#{section}")
      assert has_element?(v, "#tab-#{section}[aria-current=page]")
    end
  end

  test "only recent affected placements and paged measurement history", %{conn: conn} do
    {[n, _], [a, b, _], _} = Inventory.fleet()
    admin = init_test_session(conn, %{"admin" => "admin"})
    now = DateTime.utc_now()
    p = Nodes.placement_for(a.id)

    for k <- 0..20 do
      at = DateTime.add(now, -60 * k)

      Repo.insert!(%Minute{
        kind: "instance",
        target_id: a.id,
        node_id: n.id,
        revision: p.revision,
        state: "complete",
        minute: Minute.floor_time(at),
        finished_at: at,
        duration_ms: 37,
        facts: %{
          "external" => %{"site" => %{"ok" => true}, "api" => %{"ok" => false, "status" => 503}}
        }
      })
    end

    {:ok, node, _} = live(admin, "/nodes/#{n.id}")
    assert has_element?(node, "#measurement", a.name)
    refute has_element?(node, "#measurement", b.name)
    {:ok, site, _} = live(admin, "/instances/#{a.id}?tab=state")
    assert has_element?(site, "#measurement", "HTTP 503")
    assert has_element?(site, "#measurement", "37 мс")
    {:ok, list, _} = live(admin, "/monitoring/checks?target=#{a.id}")
    list |> element("a[aria-label='Следующая страница']") |> render_click()
    assert has_element?(list, "#monitor-list tbody tr", "HTTP 503")
    refute has_element?(list, "#monitor-list tbody tr:nth-child(2)")
    Repo.update!(Ecto.Changeset.change(p, revision: p.revision + 1))
    {:ok, site, _} = live(admin, "/instances/#{a.id}/state")
    refute has_element?(site, "#measurement", "HTTP 503")
    assert has_element?(site, "#measurement", "Нет свежих данных")
  end
end
