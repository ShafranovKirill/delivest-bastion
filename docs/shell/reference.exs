defmodule ReferenceTest do
  use DelivestWeb.ConnCase, async: false
  import Delivest.Factory

  test "render staff shell", %{conn: conn} do
    branch = insert(:branch, name: "Центр")
    staff = insert(:staff, role: insert(:role, permissions: ["admin"]))
    insert(:staff_branch, staff: staff, branch: branch)
    conn = init_test_session(conn, %{"staff_id" => staff.id, "active_branch_id" => branch.id})
    html = get(conn, ~p"/staff/b/#{branch}/orders") |> html_response(200)
    File.write!("priv/static/reference.html", html)
  end
end
