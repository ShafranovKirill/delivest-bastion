defmodule BastionWeb.DomainLiveTest do
  use BastionWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Bastion.{Domains, Nodes}

  test "owner adds an external address and sees its one-time TXT proof", %{conn: conn} do
    {:ok, node, token} = Nodes.create_node("Pilot server")
    {:ok, _, _credential} = Nodes.register(token, 1)

    assert :ok =
             Nodes.record_heartbeat(node.id, %{
               "sample_id" => "ready-1",
               "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
               "version" => "0.1.0",
               "metrics" => %{},
               "instances" => [],
               "infrastructure" => %{"ready" => true, "checks" => %{}}
             })

    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Cafe", %{}, "cafe", 18080)
    conn = init_test_session(conn, %{"admin" => "admin"})

    {:ok, index, _} = live(conn, ~p"/domains")
    assert has_element?(index, "#open-domain-create")
    refute has_element?(index, "#new-domain")

    index |> element("#open-domain-create") |> render_click()
    assert has_element?(index, "#new-domain")

    registration = form(index, "#new-domain", domain: %{hostname: "Cafe.Example.ORG."})
    render_change(registration)
    assert has_element?(index, "#domain-create-summary strong", "cafe.example.org")

    result = render_submit(registration)
    domain = Domains.list_domains() |> List.first()
    assert domain.hostname == "cafe.example.org"
    assert domain.owner == "client"
    {:ok, show, _} = follow_redirect(result, conn, ~p"/domains/#{domain.id}")
    assert has_element?(show, "#domain-details dd", "Свободен")
    assert has_element?(show, "#domain-details dd", "Клиент")
    assert has_element?(show, "#domain-details dd", "Другой DNS-провайдер")
    assert has_element?(show, "#reserve-domain-panel h2", "Привязать к франшизе")

    show
    |> form("#reserve-domain",
      binding: %{instance_id: instance_id, purpose: "site", primary: "true"}
    )
    |> render_submit()

    assert has_element?(show, "#ownership-proof")
    assert has_element?(show, "#binding-#{List.first(Domains.get_domain(domain.id).bindings).id}")
    assert render(show) =~ "TXT _delivest-verification.cafe.example.org"
    assert render(show) =~ "Ожидается"

    binding = List.first(Domains.get_domain(domain.id).bindings)

    binding
    |> Ecto.Changeset.change(
      observed_records: %{
        "authoritative" => ["1.1.1.1"],
        "public" => ["8.8.8.8"],
        "expected" => ["8.8.8.8"]
      }
    )
    |> Bastion.Repo.update!()

    {:ok, observed_show, _} = live(conn, ~p"/domains/#{domain.id}")
    assert render(observed_show) =~ "Авторитетный DNS"
    assert has_element?(observed_show, "#dns-panel-#{binding.id} dd", "Авторитетный DNS: 1.1.1.1")
    assert has_element?(observed_show, "#dns-panel-#{binding.id} dd", "Публичный DNS: 8.8.8.8")

    binding
    |> Ecto.Changeset.change(observed_records: %{"addresses" => ["9.9.9.9"]})
    |> Bastion.Repo.update!()

    {:ok, legacy_show, _} = live(conn, ~p"/domains/#{domain.id}")
    assert has_element?(legacy_show, "#dns-panel-#{binding.id} dd", "Публичный DNS: 9.9.9.9")

    {:ok, index, _} = live(conn, ~p"/domains")
    assert has_element?(index, "#domain-#{domain.id} a[href='/instances/#{instance_id}']", "Cafe")
  end

  test "domain dialog closes without saving and shows server validation errors", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, index, _} = live(conn, ~p"/domains")

    index |> element("#open-domain-create") |> render_click()
    index |> element("#domain-create-dialog button", "Отмена") |> render_click()
    refute has_element?(index, "#new-domain")
    render_submit(index, "create", %{"domain" => %{"hostname" => "stale.example.com"}})
    assert Domains.list_domains() == []

    index |> element("#open-domain-create") |> render_click()

    index
    |> form("#new-domain", domain: %{hostname: "https://pizza.example.com/path"})
    |> render_submit()

    assert has_element?(index, "#new-domain")

    assert has_element?(
             index,
             "#domain_hostname[aria-describedby=\"domain_hostname-hint domain_hostname-error-0\"]"
           )

    assert Domains.list_domains() == []
  end

  test "REG.RU zone is conditional and validated before creation", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, index, _} = live(conn, ~p"/domains")
    index |> element("#open-domain-create") |> render_click()

    refute has_element?(index, "#domain_zone")

    index
    |> form("#new-domain", domain: %{hostname: "pizza.example.com", dns_mode: "regru"})
    |> render_change()

    assert has_element?(index, "#domain_zone")

    index
    |> form("#new-domain", domain: %{zone: "other.com"})
    |> render_change()

    assert has_element?(index, "#domain_zone[aria-describedby=\"domain_zone-error-0\"]")
    assert Domains.list_domains() == []

    index
    |> form("#new-domain", domain: %{zone: "example.com"})
    |> render_submit()

    assert [%{hostname: "pizza.example.com", zone: "example.com", dns_mode: "regru"}] =
             Domains.list_domains()
  end

  test "duplicate address stays in the dialog with a field error", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})

    {:ok, _} =
      Domains.create_domain(%{
        hostname: "pizza.example.com",
        owner: "client",
        dns_mode: "external"
      })

    {:ok, index, _} = live(conn, ~p"/domains")
    index |> element("#open-domain-create") |> render_click()

    index
    |> form("#new-domain", domain: %{hostname: "pizza.example.com"})
    |> render_submit()

    assert has_element?(
             index,
             "#domain_hostname[aria-describedby=\"domain_hostname-hint domain_hostname-error-0\"]"
           )

    assert length(Domains.list_domains()) == 1
  end

  test "an existing manual address keeps a translated label", %{conn: conn} do
    {:ok, domain} = Domains.create_domain(%{hostname: "manual.example.org", dns_mode: "manual"})
    conn = init_test_session(conn, %{"admin" => "admin"})

    {:ok, index, _} = live(conn, ~p"/domains")
    assert has_element?(index, "#domain-#{domain.id} td", "Ручной режим")

    {:ok, show, _} = live(conn, ~p"/domains/#{domain.id}")
    assert has_element?(show, "#domain-details dd", "Ручной режим")
    refute has_element?(show, "#reserve-domain")
  end
end
