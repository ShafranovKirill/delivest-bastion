defmodule BastionWeb.ManagedRolloutLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Bastion.{ManagedCatalog, ManagedRollout, Nodes, Repo}
  alias Bastion.ManagedRollout.Rollout

  @release %{
    base_version: "1.0.0",
    version: "9.0.0",
    url:
      "https://github.com/ShafranovKirill/delivest/releases/download/v9.0.0/delivest-deploy-9.0.0.tar.gz",
    sha256: String.duplicate("a", 64)
  }

  setup do
    :ok = ManagedCatalog.put({:error, :unavailable})
    on_exit(fn -> ManagedCatalog.put({:error, :unavailable}) end)
    :ok
  end

  test "release and selection reasons disable start", %{conn: conn} do
    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    refute has_element?(view, "#managed-rollout-dialog")
    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-unavailable")
    assert has_element?(view, "#managed-rollout-start[disabled]")

    :ok = ManagedCatalog.put({:ok, @release})
    view |> element("#managed-rollout-dialog button[aria-label='Закрыть']") |> render_click()
    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-empty")
    assert has_element?(view, "#managed-rollout-start[disabled]")
  end

  test "all targets ignore table search and an active queue survives closing", %{conn: conn} do
    visible = installation("Visible", 18080)
    hidden = installation("Also managed", 18081)
    _installed = installation("Already installed", 18082, "9.0.0")
    :ok = ManagedCatalog.put({:ok, @release})

    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> form("#instance-search", search: "Visible") |> render_change()
    assert has_element?(view, "#instance-#{visible}")
    refute has_element?(view, "#instance-#{hidden}")

    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-release", "9.0.0")
    assert has_element?(view, "#managed-rollout-count", "2")
    assert has_element?(view, "#managed-rollout-form option[value='#{hidden}']")
    refute has_element?(view, "#managed-rollout-choices")

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "all", canary_id: hidden})
    |> render_submit()

    rollout = ManagedRollout.current()
    assert rollout.status == "running"

    assert Enum.map(rollout.items, & &1.instance_id) |> Enum.sort() ==
             Enum.sort([visible, hidden])

    assert Enum.find(rollout.items, &(&1.position == 0)).instance_id == hidden
    assert has_element?(view, "#managed-rollout-progress", "9.0.0")
    assert has_element?(view, "#managed-rollout-start[disabled]")

    view |> element("#managed-rollout-dialog button[aria-label='Закрыть']") |> render_click()
    refute has_element?(view, "#managed-rollout-dialog")
    assert has_element?(view, "#managed-rollout-indicator")
    assert Repo.get!(Rollout, rollout.id).status == "running"

    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-progress")
    view |> element("button[phx-click=managed_rollout_pause]") |> render_click()
    assert Repo.get!(Rollout, rollout.id).status == "paused"
    assert has_element?(view, "#managed-rollout-start[disabled]")
    view |> element("button[phx-click=managed_rollout_resume]") |> render_click()
    assert Repo.get!(Rollout, rollout.id).status == "running"

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "all", canary_id: hidden})
    |> render_submit()

    assert has_element?(view, "#managed-rollout-error")
    assert Repo.aggregate(Rollout, :count) == 1
  end

  test "selected mode shows only selected eligible canaries", %{conn: conn} do
    first = installation("First", 18083)
    second = installation("Second", 18084)
    :ok = ManagedCatalog.put({:ok, @release})
    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> element("#managed-rollout-open") |> render_click()

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "selected"})
    |> render_change()

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "selected", instance_ids: [first]})
    |> render_change()

    assert has_element?(view, "#managed-rollout-choices input[value='#{second}']")
    assert has_element?(view, "#managed-rollout-form option[value='#{first}']")
    refute has_element?(view, "#managed-rollout-form option[value='#{second}']")
    assert has_element?(view, "#managed-rollout-count", "1")
  end

  test "submit rejects a release changed after preview", %{conn: conn} do
    id = installation("Changing release", 18085)
    :ok = ManagedCatalog.put({:ok, @release})
    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-release", "9.0.0")

    next_release = %{
      @release
      | version: "10.0.0",
        url:
          "https://github.com/ShafranovKirill/delivest/releases/download/v10.0.0/delivest-deploy-10.0.0.tar.gz"
    }

    :ok = ManagedCatalog.put({:ok, next_release})
    send(view.pid, :tick)
    assert has_element?(view, "#managed-rollout-release", "9.0.0")

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "all", canary_id: id})
    |> render_submit()

    assert has_element?(view, "#managed-rollout-error")
    assert Repo.aggregate(Rollout, :count) == 0
  end

  test "all scope requires a new confirmation when a franchise becomes eligible", %{conn: conn} do
    first = installation("Initially eligible", 18086)
    second = installation("Becomes eligible", 18087, "9.0.0")
    :ok = ManagedCatalog.put({:ok, @release})

    {:ok, view, _} = live(log_in(conn), ~p"/instances")
    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-count", "1")

    second
    |> Nodes.placement_for()
    |> Ecto.Changeset.change(observed_release: "1.0.0")
    |> Repo.update!()

    send(view.pid, :tick)
    assert has_element?(view, "#managed-rollout-count", "1")

    start =
      form(view, "#managed-rollout-form", managed_rollout: %{scope: "all", canary_id: first})

    render_submit(start)
    assert has_element?(view, "#managed-rollout-error", "Состав изменился")
    assert has_element?(view, "#managed-rollout-count", "2")
    assert Repo.aggregate(Rollout, :count) == 0

    render_submit(start)

    assert Enum.sort(Enum.map(ManagedRollout.current().items, & &1.instance_id)) ==
             Enum.sort([first, second])
  end

  defp log_in(conn), do: init_test_session(conn, %{"admin" => "admin"})

  defp installation(name, port, version \\ "1.0.0") do
    {:ok, node, _} = Nodes.create_node(name)
    id = Ecto.UUID.generate()
    {:ok, placement} = Nodes.prepare_instance(node.id, id, name, %{}, name, port)

    placement
    |> Ecto.Changeset.change(observed_state: "running", observed_release: version)
    |> Repo.update!()

    id
  end
end
