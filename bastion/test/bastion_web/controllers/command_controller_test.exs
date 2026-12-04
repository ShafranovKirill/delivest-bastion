defmodule BastionWeb.CommandControllerTest do
  use BastionWeb.ConnCase, async: true

  alias Bastion.Domains.Domain
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.Node
  alias Bastion.Repo

  test "command results require the admin session", %{conn: conn} do
    assert redirected_to(get(conn, ~p"/command/search?q=тест")) == ~p"/login"
  end

  test "search includes section links, current records and legacy franchises by site", %{
    conn: conn
  } do
    conn = init_test_session(conn, %{"admin" => "admin"})

    instance =
      Repo.insert!(%Instance{
        id: Ecto.UUID.generate(),
        name: "Суши Лайк",
        transport: "agent",
        hosts: %{"site" => "store.example.test"}
      })

    node = Repo.insert!(%Node{name: "Сервер example", install_status: "ready"})
    domain = Repo.insert!(%Domain{hostname: "example.test", dns_mode: "manual"})

    assert %{"results" => results} =
             conn |> get(~p"/command/search?q=example") |> json_response(200)

    assert Enum.map(results, & &1["path"]) == [
             ~p"/instances/#{instance.id}",
             ~p"/nodes/#{node.id}",
             ~p"/domains/#{domain.id}"
           ]

    assert %{"results" => [%{"path" => "/instances"}]} =
             conn |> get(~p"/command/search?q=франш") |> json_response(200)

    assert %{"results" => [%{"label" => "Суши Лайк"}]} =
             conn |> get(~p"/command/search?q=СУШИ") |> json_response(200)
  end
end
