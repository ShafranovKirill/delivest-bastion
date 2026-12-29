defmodule BastionWeb.LinksTest do
  use BastionWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Bastion.{Landing, Repo}
  alias Bastion.Landing.{Link, Source, Lead, Event}

  @attrs %{
    "name" => "Промо",
    "destination" => "/#contacts",
    "utm_source" => "telegram",
    "utm_medium" => "partner",
    "utm_campaign" => "Кафе & Бар + чай",
    "placement" => "Пост"
  }
  defp lead(id), do: %{"request_id" => id, "contact" => "123456", "session_id" => "s1"}

  test "protected editor, preview, list, rename, copy, versions and archive", %{conn: conn} do
    for path <- ~w(/leads /leads/1 /landing/links /landing/links/new /landing/links/1) do
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, path)
    end

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, editor, _} = live(conn, "/landing/links/new")
    form = form(editor, "#link-editor", link: @attrs)
    assert render_change(form) =~ "dl_ref="
    assert Repo.aggregate(Event, :count) == 0
    render_submit(form)
    link = Repo.one!(Link)
    assert_redirect(editor, "/landing/links/#{link.id}")
    url = Link.url(link, "https://delivest.ru/?utm_source=wrong")
    assert %URI{fragment: "contacts", host: "delivest.ru", query: q} = URI.parse(url)
    assert URI.decode_query(q) == Map.put(link.tags, "dl_ref", link.code)
    refute Link.change(Link.draft(), Map.put(@attrs, "destination", "//evil.test")).valid?
    {:ok, _, html} = live(conn, "/landing/links")
    assert html =~ link.code
    {:ok, card, _} = live(conn, "/landing/links/#{link.id}")
    {:ok, lead} = Landing.record_lead(Map.put(lead("before"), "dl_ref", link.code))
    assert has_element?(card, "a[href='/leads?link_id=#{link.id}']")
    {:ok, _} = Landing.record_lead(lead("unrelated"))

    filters =
      URI.encode_query(%{
        link_id: link.id,
        source: "telegram",
        campaign: @attrs["utm_campaign"],
        status: "new",
        period: "today",
        intent: "other"
      })

    {:ok, registry, _} = live(conn, "/leads?" <> filters)
    assert has_element?(registry, "#lead-open-#{lead.id}")
    refute has_element?(registry, "#leads tbody tr:nth-child(2)")
    render_submit(form(card, "#rename-link", name: "Новое"))
    assert Repo.get!(Lead, lead.id).snapshot["link_name"] == "Промо"
    assert render_click(element(card, "[phx-click=archive]")) =~ "Архив"

    for mode <- ["copy", "version"] do
      {:ok, edit, _} = live(conn, "/landing/links/new?#{mode}=#{link.id}")

      render_submit(
        form(edit, "#link-editor", link: %{"name" => mode, "utm_campaign" => "Весна"})
      )

      created = Repo.get_by!(Link, name: mode)
      assert created.code != link.code
      assert created.previous_id == if(mode == "copy", do: nil, else: link.id)
    end

    assert {:ok, after_archive} =
             Landing.record_lead(
               Map.merge(lead("after"), %{"dl_ref" => link.code, "utm_source" => "fake"})
             )

    assert after_archive.link_id == link.id
    assert after_archive.snapshot["mismatch"]
    assert after_archive.source == "telegram"
    assert after_archive.snapshot["campaign"] == @attrs["utm_campaign"]
  end

  test "public API and conversion use the same immutable assignment", %{conn: conn} do
    link = Repo.insert!(Link.change(Link.draft(), @attrs))

    tags =
      Map.merge(link.tags, %{
        "dl_ref" => link.code,
        "entry_path" => "/",
        "first_session_id" => "s1"
      })

    for id <- ["e1", "e2"] do
      event =
        Map.merge(tags, %{
          "event_id" => id,
          "session_id" => "s1",
          "event" => "page_view",
          "path" => "/?name=secret"
        })

      assert %{"ok" => true} = conn |> post("/api/landing/events", event) |> json_response(202)
      assert Repo.get_by!(Event, event_id: id).path == "/"

      assert %{"saved" => true} =
               conn |> post("/api/landing/leads", Map.merge(lead(id), tags)) |> json_response(202)
    end

    assert %{visits: 1, leads: 2, conversion: "100.0%", views: 2} = Link.stats([link.id])[link.id]
    assert %{visits: 1, leads: 2} = Link.stats([link.id], "today")[link.id]

    {:ok, card, _} =
      live(init_test_session(conn, %{"admin" => "admin"}), "/landing/links/#{link.id}?period=30")

    assert has_element?(card, "a[href='/leads?link_id=#{link.id}&period=30']", "2")
    assert [%{source: "telegram", views: 2}] = Landing.Reports.sources("7")
  end

  test "unknown code, partial UTM, ad, external referrer, self and legacy" do
    for {raw, source} <- [
          {%{}, "Прямой / источник неизвестен"},
          {%{"referrer" => "https://delivest.ru/path"}, "Прямой / источник неизвестен"},
          {%{"dl_ref" => "unknown", "utm_campaign" => "42", "yclid" => "123"}, "yandex"},
          {%{"dl_ref" => "unknown", "utm_source" => "vk", "yclid" => "123"}, "vk"},
          {%{"referrer" => "https://m.vk.com"}, "VK"},
          {%{"referrer" => "https://user:pass@shop.example/private?x=y#secret"}, "shop.example"}
        ] do
      {:ok, row} = Landing.record_lead(Map.merge(lead(Ecto.UUID.generate()), raw))
      assert row.source == source
      refute inspect(row.attribution) =~ "secret"
      assert row.link_id == nil
    end

    old =
      Repo.insert!(%Lead{
        request_id: "legacy",
        contact: "12345",
        session_id: "old",
        attribution: %{"referrer" => "https://google.com/?old"}
      })

    Source.backfill()
    assert %{source: "Google", link_id: nil} = Repo.reload!(old)
    assert Repo.reload!(old).attribution == old.attribution
  end

  test "first measured visit is distinct from the lead source and requires tracking" do
    assert {:ok, _} =
             Landing.record_event(%{
               "event_id" => "first",
               "session_id" => "previous",
               "event" => "page_view",
               "utm_source" => "vk"
             })

    attrs = %{"first_session_id" => "previous", "utm_source" => "telegram"}
    assert {:ok, row} = Landing.record_lead(Map.merge(lead("tracked"), attrs))
    assert row.snapshot["first_label"] == "vk"
    assert row.source == "telegram"
    assert {:ok, _} = Landing.update_settings(%{"tracking_enabled" => false})
    assert {:ok, untracked} = Landing.record_lead(Map.merge(lead("disabled"), attrs))
    assert untracked.source == "telegram"
    refute untracked.attribution["first_session_id"]
    refute untracked.snapshot["first_label"]
  end
end
