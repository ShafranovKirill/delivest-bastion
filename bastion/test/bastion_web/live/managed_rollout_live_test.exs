defmodule BastionWeb.ManagedRolloutLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Bastion.Instances.Instance
  alias Bastion.ManagedRollout.Rollout
  alias Bastion.Repo

  test "renders the rollout form and rejects an empty selected group", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, view, _html} = live(conn, ~p"/instances")

    refute has_element?(view, "#managed-rollout-dialog")
    view |> element("#managed-rollout-open") |> render_click()

    assert has_element?(view, "#managed-rollout-form select[name='managed_rollout[scope]']")
    assert has_element?(view, "#managed-rollout-form select[name='managed_rollout[canary_id]']")

    view
    |> form("#managed-rollout-form", managed_rollout: %{scope: "selected", canary_id: ""})
    |> render_submit()

    assert render(view) =~ "empty_selection"
  end

  test "search does not filter rollout choices and closing leaves the operation running", %{
    conn: conn
  } do
    visible =
      Repo.insert!(%Instance{id: Ecto.UUID.generate(), name: "Visible", transport: "node"})

    hidden =
      Repo.insert!(%Instance{id: Ecto.UUID.generate(), name: "Also managed", transport: "node"})

    rollout =
      Repo.insert!(%Rollout{
        version: "1.25.0",
        url: "https://example.test/package",
        sha256: String.duplicate("a", 64),
        requested_by: "admin",
        status: "running"
      })

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, view, _html} = live(conn, ~p"/instances")

    view |> form("#instance-search", search: "Visible") |> render_change()
    assert has_element?(view, "#instance-#{visible.id}")
    refute has_element?(view, "#instance-#{hidden.id}")
    refute has_element?(view, "#managed-rollout-progress")

    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-form option[value='#{hidden.id}']")
    assert has_element?(view, "#managed-rollout-progress", "1.25.0")

    view |> element("#managed-rollout-dialog button[aria-label='Закрыть']") |> render_click()
    refute has_element?(view, "#managed-rollout-dialog")
    assert Repo.get!(Rollout, rollout.id).status == "running"

    view |> element("#managed-rollout-open") |> render_click()
    assert has_element?(view, "#managed-rollout-progress")

    assert has_element?(
             view,
             "button[phx-click=managed_rollout_pause][phx-value-id='#{rollout.id}']"
           )
  end
end
