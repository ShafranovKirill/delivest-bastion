defmodule BastionWeb.LandingTest do
  use BastionWeb.ConnCase, async: false
  import Ecto.Query
  import Phoenix.LiveViewTest
  alias Bastion.{Landing, Repo}
  alias Bastion.Landing.{Event, Lead, LeadDelivery, LeadNotification, Link}

  setup do
    previous = Application.get_env(:bastion, :telegram_bot_token)
    chat_id = Application.get_env(:bastion, :telegram_chat_id)

    on_exit(fn ->
      Application.put_env(:bastion, :telegram_bot_token, previous)
      Application.put_env(:bastion, :telegram_chat_id, chat_id)
    end)

    :ok
  end

  defp jobs do
    Repo.all(
      from j in Oban.Job, where: j.worker == "Bastion.Landing.LeadNotification", order_by: j.id
    )
  end

  defp event,
    do: %{
      "event_id" => "event-1",
      "session_id" => "session-1",
      "event" => "page_view",
      "path" => "/",
      "utm_source" => "yandex"
    }

  defp lead,
    do: %{
      "request_id" => "request-1",
      "session_id" => "lead-#{inspect(self())}",
      "contact" => "+79991112233",
      "utm_source" => "yandex"
    }

  test "public config is allowlisted and admin page requires login", %{conn: conn} do
    assert %{"tracking_enabled" => true, "metrika_enabled" => false} =
             conn |> get("/api/landing/config") |> json_response(200)

    refute Map.has_key?(conn |> get("/api/landing/config") |> json_response(200), "yandex_token")
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, "/landing")
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), "/landing")
    assert html =~ ~s(id="landing-overview")
  end

  test "franchise referrals show a readable source and retain raw attribution", %{conn: conn} do
    for {placement, label} <- [
          {"delivest_sidebar", "Сайдбар"},
          {"delivest_footer", "Подвал сайта"}
        ] do
      attrs =
        lead()
        |> Map.put("request_id", placement)
        |> Map.put("name", "Иван")
        |> Map.merge(%{
          "utm_source" => "partner.example",
          "utm_medium" => "referral",
          "utm_campaign" => "Кафе и Бар",
          "utm_content" => placement
        })

      assert {:ok, saved} = Landing.record_lead(attrs)
      path = "/leads/#{saved.id}"
      {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), path)

      assert html =~ "Иван"

      assert list_html(conn) =~
               ~s(data-label="Источник">Кафе и Бар · partner.example · #{label}</td>)

      assert html =~ "Источник: Кафе и Бар · partner.example · #{label}"
      assert html =~ placement
      assert html =~ "referral"
      assert html =~ "Кафе и Бар"
    end
  end

  test "franchise source omits a duplicate site name", %{conn: conn} do
    attrs =
      Map.merge(lead(), %{
        "utm_source" => "partner.example",
        "utm_medium" => "referral",
        "utm_campaign" => "partner.example",
        "utm_content" => "delivest_footer"
      })

    assert {:ok, saved} = Landing.record_lead(attrs)

    {:ok, _, html} =
      live(init_test_session(conn, %{"admin" => "admin"}), "/leads/#{saved.id}")

    assert list_html(conn) =~ ~s(data-label="Источник">partner.example · Подвал сайта</td>)
    refute html =~ "partner.example · partner.example"
  end

  test "ad sources retain their existing label", %{conn: conn} do
    attrs = Map.merge(lead(), %{"utm_medium" => "cpc", "utm_campaign" => "42"})
    assert {:ok, saved} = Landing.record_lead(attrs)
    path = "/leads/#{saved.id}"
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), path)

    assert list_html(conn) =~ ~s(data-label="Источник">yandex</td>)
    refute html =~ "Источник: yandex"
  end

  test "events validate and deduplicate", %{conn: conn} do
    assert %{"ok" => true} = conn |> post("/api/landing/events", event()) |> json_response(202)
    assert %{"ok" => true} = conn |> post("/api/landing/events", event()) |> json_response(202)
    assert Repo.aggregate(Event, :count) == 1
    assert Landing.summary("7").sessions == 1

    assert conn
           |> post("/api/landing/events", Map.put(event(), "event", "made_up"))
           |> json_response(422)

    assert conn
           |> post(
             "/api/landing/events",
             Map.put(event(), "utm_source", String.duplicate("a", 501))
           )
           |> json_response(422)
  end

  test "leads save with analytics off, deduplicate and ignore honeypot", %{conn: conn} do
    assert {:ok, _} = Landing.update_settings(%{"tracking_enabled" => false})
    Application.put_env(:bastion, :telegram_chat_id, 42)
    assert conn |> post("/api/landing/events", event()) |> json_response(422)
    first = conn |> post("/api/landing/leads", lead()) |> json_response(202)
    assert first["saved"] == true
    assert conn |> post("/api/landing/leads", lead()) |> json_response(202) == first
    assert Repo.aggregate(Lead, :count) == 1

    assert [%LeadDelivery{id: delivery_id, chat_id: "42", state: "pending"}] =
             LeadNotification.deliveries(first["lead_id"])

    assert [%Oban.Job{args: %{"lead_delivery_id" => ^delivery_id}}] = jobs()

    assert %{"saved" => false} =
             conn
             |> post("/api/landing/leads", Map.put(lead(), "website", "spam"))
             |> json_response(202)

    assert conn
           |> post("/api/landing/leads", Map.put(lead(), "contact", "x"))
           |> json_response(422)
  end

  test "settings reject invalid URL and preserve secret on blank update" do
    assert {:ok, _} =
             Landing.update_settings(%{
               "new_yandex_token" => "secret",
               "metrika_counter_id" => "123",
               "metrika_enabled" => true
             })

    assert {:ok, settings} =
             Landing.update_settings(%{
               "new_yandex_token" => "",
               "canonical_url" => "https://example.com"
             })

    assert settings.yandex_token == "secret"
    assert {:error, _} = Landing.update_settings(%{"canonical_url" => "http://unsafe.test"})
    assert {:error, _} = Landing.update_settings(%{"direct_campaign_ids" => [-1]})
  end

  test "notification failure does not remove an accepted lead", %{conn: conn} do
    Application.put_env(:bastion, :telegram_bot_token, "test-bot")
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})
    response = conn |> post("/api/landing/leads", lead()) |> json_response(202)

    Req.Test.stub(Bastion.Http, fn conn ->
      Req.Test.json(conn, %{"ok" => false, "description" => "unavailable"})
    end)

    [job] = jobs()
    assert {:error, {:telegram_rejected, 200}} = LeadNotification.perform(job)

    assert [%LeadDelivery{chat_id: "42", state: "failed"}] =
             LeadNotification.deliveries(response["lead_id"])

    assert Repo.aggregate(Lead, :count) == 1
  end

  test "failed delivery keeps the original link snapshot through rename and retry", %{conn: conn} do
    Application.put_env(:bastion, :telegram_bot_token, "test-bot")
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})

    link =
      Repo.insert!(
        Link.change(Link.draft(), %{
          "name" => "Исходная ссылка",
          "destination" => "/#contacts",
          "utm_source" => "telegram",
          "utm_medium" => "partner",
          "utm_campaign" => "Исходная кампания",
          "placement" => "Пост"
        })
      )

    attrs = Map.put(lead(), "dl_ref", link.code)
    response = conn |> post("/api/landing/leads", attrs) |> json_response(202)
    [job] = jobs()
    Req.Test.stub(Bastion.Http, &Req.Test.json(&1, %{"ok" => false}))
    assert {:error, {:telegram_rejected, 200}} = LeadNotification.perform(job)

    link
    |> Link.change(%{
      "name" => "Новая ссылка",
      "utm_source" => "telegram",
      "utm_medium" => "partner",
      "utm_campaign" => "Новая кампания"
    })
    |> Repo.update!()

    assert conn |> post("/api/landing/leads", attrs) |> json_response(202) == response
    assert Repo.aggregate(Lead, :count) == 1
    assert length(jobs()) == 1

    saved = Repo.get!(Lead, response["lead_id"])
    assert saved.snapshot["link_name"] == "Исходная ссылка"
    assert saved.snapshot["campaign"] == "Исходная кампания"
    [delivery] = LeadNotification.deliveries(saved.id)
    assert {:ok, _} = LeadNotification.retry(saved.id, delivery.id)
    assert length(jobs()) == 2

    Req.Test.stub(
      Bastion.Http,
      &Req.Test.json(&1, %{"ok" => true, "result" => %{"message_id" => 19}})
    )

    assert :ok = LeadNotification.perform(List.last(jobs()))

    assert [%LeadDelivery{state: "delivered", telegram_message_id: 19}] =
             LeadNotification.deliveries(saved.id)

    assert Repo.aggregate(Lead, :count) == 1
  end

  test "lead requests are limited per session", %{conn: conn} do
    for index <- 1..10 do
      attrs =
        lead() |> Map.put("session_id", "rate-session") |> Map.put("request_id", "rate-#{index}")

      assert conn |> post("/api/landing/leads", attrs) |> json_response(202)
    end

    attrs = lead() |> Map.put("session_id", "rate-session") |> Map.put("request_id", "rate-11")
    assert conn |> post("/api/landing/leads", attrs) |> json_response(429)
  end

  test "retrying a lead notification never repeats a successful recipient", %{conn: conn} do
    Application.put_env(:bastion, :telegram_bot_token, "test-bot")

    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42", "43"]})
    response = conn |> post("/api/landing/leads", lead()) |> json_response(202)
    assert conn |> post("/api/landing/leads", lead()) |> json_response(202) == response

    owner = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      payload = Jason.decode!(body)
      id = payload["chat_id"]
      [_, url] = String.split(payload["text"], "\n", parts: 2)
      assert URI.parse(url).path == "/leads/#{response["lead_id"]}"
      assert URI.parse(url).query == nil
      refute payload["text"] =~ lead()["contact"]
      send(owner, {:telegram, id})

      case id do
        "42" -> Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 17}})
        "43" -> Req.Test.json(conn, %{"ok" => false, "description" => "unavailable"})
      end
    end)

    [first, second] = jobs()
    assert :ok = LeadNotification.perform(first)
    assert {:error, {:telegram_rejected, 200}} = LeadNotification.perform(second)
    assert_received {:telegram, "42"}
    assert_received {:telegram, "43"}
    id = response["lead_id"]
    [ok, failed] = LeadNotification.deliveries(id)
    assert {:error, :unavailable} = LeadNotification.retry(id, ok.id)
    assert {:error, :unavailable} = LeadNotification.retry(id + 1, failed.id)
    {:ok, v, _} = live(init_test_session(conn, %{"admin" => "admin"}), "/leads?telegram=failed")
    render_click(element(v, "#lead-open-#{id}"))
    render_click(element(v, "#lead-delivery-#{failed.id} button"))
    assert has_element?(v, "#lead-delivery-#{failed.id}", "Ожидает отправки")
    assert {:error, :unavailable} = LeadNotification.retry(id, failed.id)
    assert length(jobs()) == 3
    assert Repo.get!(Lead, id).status == "new"

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(owner, {:telegram, Jason.decode!(body)["chat_id"]})
      Req.Test.json(conn, %{"ok" => true, "result" => %{"message_id" => 18}})
    end)

    assert :ok = LeadNotification.perform(first)
    assert :ok = LeadNotification.perform(second)
    assert_received {:telegram, "43"}
    refute_received {:telegram, "42"}

    assert [
             %LeadDelivery{chat_id: "42", state: "delivered", telegram_message_id: 17},
             %LeadDelivery{chat_id: "43", state: "delivered", telegram_message_id: 18}
           ] = LeadNotification.deliveries(response["lead_id"])
  end

  test "a replacement recipient cannot receive an older lead", %{conn: conn} do
    Application.put_env(:bastion, :telegram_bot_token, "test-bot")
    Application.put_env(:bastion, :telegram_chat_id, 44)
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})
    response = conn |> post("/api/landing/leads", lead()) |> json_response(202)
    [job] = jobs()

    Req.Test.stub(Bastion.Http, &Req.Test.json(&1, %{"ok" => false}))
    assert {:error, {:telegram_rejected, 200}} = LeadNotification.perform(job)
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => []})
    assert conn |> post("/api/landing/leads", lead()) |> json_response(202) == response

    Req.Test.stub(Bastion.Http, fn _conn -> flunk("The new or revoked chat was called") end)
    assert :ok = LeadNotification.perform(job)
    assert jobs() == [job]

    assert [%LeadDelivery{chat_id: "42", state: "cancelled"}] =
             LeadNotification.deliveries(response["lead_id"])
  end

  test "a lead with no configured recipients remains visible without later backfill", %{
    conn: conn
  } do
    Application.put_env(:bastion, :telegram_chat_id, nil)
    response = conn |> post("/api/landing/leads", lead()) |> json_response(202)
    assert response["saved"]
    assert Repo.get!(Lead, response["lead_id"]).telegram_recipients_captured
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})
    assert conn |> post("/api/landing/leads", lead()) |> json_response(202) == response
    assert jobs() == []
  end

  test "a transport timeout is shown for review and never retried", %{conn: conn} do
    Application.put_env(:bastion, :telegram_bot_token, "test-bot")
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})
    response = conn |> post("/api/landing/leads", lead()) |> json_response(202)
    [job] = jobs()
    owner = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(owner, :telegram)
      Req.Test.transport_error(conn, :timeout)
    end)

    assert :ok = LeadNotification.perform(job)
    assert_received :telegram
    assert :ok = LeadNotification.perform(job)
    refute_received :telegram

    assert [%LeadDelivery{chat_id: "42", state: "unknown", telegram_message_id: nil}] =
             LeadNotification.deliveries(response["lead_id"])

    lead = Repo.get!(Lead, response["lead_id"])
    Repo.update!(Ecto.Changeset.change(lead, inserted_at: ~U[2026-01-01 10:00:00Z]))
    path = "/leads/#{lead.id}"
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), path)
    assert html =~ "Требуется сверка с чатом"
  end

  test "the lead, its recipients and all their jobs roll back together" do
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42", "43"]})

    assert {:error, :rollback} =
             Repo.transaction(fn ->
               assert {:ok, saved} = Landing.record_lead(lead())
               assert length(LeadNotification.deliveries(saved.id)) == 2
               assert length(jobs()) == 2
               Repo.rollback(:rollback)
             end)

    assert Repo.aggregate(Lead, :count) == 0
    assert Repo.aggregate(LeadDelivery, :count) == 0
    assert jobs() == []
  end

  test "legacy jobs capture recipients once, and previously attempted jobs need review" do
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["42"]})
    original = Repo.insert!(Lead.changeset(%Lead{}, lead()))

    legacy = %Oban.Job{args: %{"lead_id" => original.id}, attempt: 1}
    assert :ok = LeadNotification.perform(legacy)
    assert {:ok, _} = Landing.update_settings(%{"telegram_chat_ids" => ["43"]})
    assert :ok = LeadNotification.perform(legacy)

    assert [%LeadDelivery{chat_id: "42", state: "pending"}] =
             LeadNotification.deliveries(original.id)

    attrs = Map.put(lead(), "request_id", "legacy-retried")
    previously_attempted = Repo.insert!(Lead.changeset(%Lead{}, attrs))

    assert {:cancel, :recipient_snapshot_missing} =
             LeadNotification.perform(%Oban.Job{
               args: %{"lead_id" => previously_attempted.id},
               attempt: 2
             })

    assert LeadNotification.deliveries(previously_attempted.id) == []
    assert length(jobs()) == 1
  end

  test "bot user agent cannot record events", %{conn: conn} do
    assert conn
           |> put_req_header("user-agent", "crawler bot")
           |> post("/api/landing/events", event())
           |> json_response(422)

    assert Repo.aggregate(Event, :count) == 0
  end

  test "admin saves settings, validates errors and never displays token", %{conn: conn} do
    {:ok, live, _} = live(init_test_session(conn, %{"admin" => "admin"}), "/landing")
    render_click(element(live, "#landing-tab-settings"))

    html =
      live
      |> form("form[phx-submit='save']", %{
        "settings" => %{
          "canonical_url" => "https://example.com",
          "new_yandex_token" => "private-token",
          "metrika_counter_id" => "123"
        }
      })
      |> render_submit()

    assert Landing.settings().canonical_url == "https://example.com"
    assert Landing.settings().yandex_token == "private-token"
    refute html =~ "private-token"

    html =
      live
      |> form("form[phx-submit='save']", %{
        "settings" => %{"canonical_url" => "http://unsafe.test", "new_yandex_token" => ""}
      })
      |> render_submit()

    assert html =~ "must be an HTTPS URL"
    refute html =~ "private-token"
    assert Landing.settings().canonical_url == "https://example.com"
  end

  test "admin changes lead status", %{conn: conn} do
    assert {:ok, lead} = Landing.record_lead(lead())
    {:ok, live, _} = live(init_test_session(conn, %{"admin" => "admin"}), "/leads")
    assert has_element?(live, "#landing-lead-#{lead.id}", lead.contact)
    details = render_click(element(live, "#lead-open-#{lead.id}"))
    assert details =~ lead.contact
    assert details =~ "Атрибуция"

    live
    |> form("#lead-status-#{lead.id}", %{"status" => "contacted"})
    |> render_submit()

    assert has_element?(live, "#lead-history", "admin · Новая → Связались")
    render_click(element(live, "#staff-header-back"))
    assert has_element?(live, "#landing-lead-#{lead.id}", "Связались")
    assert Repo.get!(Lead, lead.id).status == "contacted"
    assert {:error, :stale} = Landing.Leads.change_status(lead, "closed", "other")
    assert {:ok, _} = Landing.Leads.change_status(lead, "contacted", "admin")
    assert length(Landing.Leads.history(lead.id)) == 1
  end

  defp list_html(conn) do
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), "/leads")
    html
  end

  test "all 205 rows, private search, oldest card and back", %{conn: conn} do
    rows = Bastion.Inventory.leads()
    oldest = List.last(rows)
    Repo.update!(Ecto.Changeset.change(oldest, inserted_at: ~U[2025-01-01 10:00:00Z]))
    query = Landing.Leads.query(%{}, "", "asc")

    ids =
      for n <- 1..11,
          row <- BastionWeb.Shared.Page.query(query, %{page: n, size: 20}).items,
          do: row.id

    assert ids == Enum.map(rows, & &1.id)
    {:ok, v, _} = live(init_test_session(conn, %{"admin" => "admin"}), "/leads")
    assert has_element?(v, "[data-pagination]", "205")
    assert has_element?(v, "#leads-filters[method=post]")

    v
    |> form("#leads-filters", contact_search: oldest.contact, source: "vk", sort: "desc")
    |> render_change()

    path = assert_patch(v)
    refute path =~ "demo205"
    assert has_element?(v, "#lead-open-#{oldest.id}")
    refute has_element?(v, "[data-pagination]")
    render_click(element(v, "#lead-open-#{oldest.id}"))
    assert has_element?(v, "#staff-header-back")
    v |> form("#lead-status-#{oldest.id}", status: "qualified") |> render_submit()
    render_click(element(v, "#staff-header-back"))
    assert_patch(v)
    assert has_element?(v, "#landing-lead-#{oldest.id}", "Подходит")
    assert has_element?(v, "#leads-q[value='#{oldest.contact}']")
    render_click(element(v, "#leads-filters a", "Сбросить"))
    assert has_element?(v, "[data-pagination]", "205")
    assert has_element?(v, "#leads-filters[method=post]")
  end

  test "old bookmarks keep public filters only", %{conn: conn} do
    conn = init_test_session(conn, %{"admin" => "admin"})

    assert {:error, {:live_redirect, %{to: "/leads/42?page=2&period=30"}}} =
             live(conn, "/landing?tab=leads&lead=42&period=30&page=2&q=private")

    assert {:error, {:live_redirect, %{to: "/leads"}}} = live(conn, "/landing?tab=leads")
  end
end
