defmodule BastionWeb.LandingReportsTest do
  use BastionWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Bastion.{Landing, Repo}
  alias Bastion.Landing.{Event, Lead}

  test "counts distinct viewed sessions and opens exactly the leads behind each row", %{
    conn: conn
  } do
    for i <- 1..10 do
      {:ok, _} =
        Landing.record_event(%{
          "event_id" => "view-#{i}",
          "session_id" => "private-#{i}",
          "event" => "page_view",
          "utm_source" => "Сеть #{i}"
        })
    end

    for {i, n} <- [{1, 1}, {1, 2}, {2, 3}] do
      {:ok, _} =
        Landing.record_lead(%{
          "request_id" => "request-#{n}",
          "session_id" => "private-#{i}",
          "contact" => "contact-#{n}",
          "utm_source" => "Сеть #{i}"
        })
    end

    assert %{sessions: 10, leads: 3, conversion: "20.0%"} = Landing.summary()

    Repo.insert!(%Lead{
      request_id: "offline",
      session_id: "unseen",
      contact: "contact-4",
      attribution: %{"referrer" => "https://external.test/?secret=1"}
    })

    Repo.insert!(%Event{
      event_id: "repeat",
      session_id: "private-1",
      event: "page_view",
      attribution: %{"utm_source" => "Сеть 1"}
    })

    assert %{sessions: 10, views: 11, leads: 4, conversion: "20.0%"} = Landing.summary()
    conn = init_test_session(conn, %{"admin" => "admin"})

    for {tab, total, count} <- [{"sources", 11, 4}, {"visits", 10, 3}] do
      {:ok, _, html} = live(conn, "/landing/#{tab}?period=30")
      refute html =~ "private-"
      refute html =~ "contact-"
      refute html =~ "secret=1"

      links =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("#landing-#{tab} tbody a")
        |> LazyHTML.attribute("href")

      assert length(links) == total

      ids =
        for link <- links, reduce: [] do
          acc ->
            assert link =~ "period=30"
            {:ok, _, registry} = live(conn, link)

            found =
              registry
              |> LazyHTML.from_document()
              |> LazyHTML.query("#leads tbody tr[id]")
              |> LazyHTML.attribute("id")

            params = URI.decode_query(URI.parse(link).query)

            expected =
              case params do
                %{"source" => source} ->
                  %{"Сеть 1" => 2, "Сеть 2" => 1, "external.test" => 1}[source] || 0

                %{"visit" => id} ->
                  %{"private-1" => 2, "private-2" => 1}[Repo.get!(Event, id).session_id] || 0
              end

            assert length(found) == expected
            found ++ acc
        end

      assert length(Enum.uniq(ids)) == count
    end
  end

  test "protected pages, settings bookmark and disabled measurements", %{conn: conn} do
    for tab <- ~w(visits sources advertising settings) do
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, "/landing/#{tab}")
    end

    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, _} = Landing.update_settings(%{"tracking_enabled" => false})

    for path <- ["/landing", "/landing/visits", "/landing/sources"] do
      {:ok, _, html} = live(conn, path)
      assert html =~ "Измерения недоступны"
    end

    {:ok, _, html} = live(conn, "/landing/advertising")
    assert html =~ "Данные ещё не загружены"

    assert {:error, {:live_redirect, %{to: "/landing/settings?period=30"}}} =
             live(conn, "/landing?tab=settings&period=30")

    {:ok, _, html} = live(conn, "/landing/settings?period=30")
    assert html =~ "landing-settings-form"
  end

  test "advertising preserves paid campaign snapshot, cost and timestamp on failure", %{
    conn: conn
  } do
    {:ok, _} =
      Landing.update_settings(%{
        "new_yandex_token" => "private",
        "metrika_counter_id" => "123",
        "direct_login" => "test",
        "direct_currency" => "RUB"
      })

    insert = fn id, medium, campaign ->
      {:ok, _} =
        Landing.record_lead(%{
          "request_id" => id,
          "session_id" => id,
          "contact" => "private-contact",
          "utm_source" => "yandex",
          "utm_medium" => medium,
          "utm_campaign" => campaign
        })
    end

    insert.("paid", "cpc", "11")
    insert.("other", "cpc", "22")
    insert.("organic", "organic", "11")

    Req.Test.stub(Bastion.Http, fn c ->
      if c.request_path == "/stat/v1/data",
        do: Req.Test.json(c, %{"totals" => [14]}),
        else: Plug.Conn.send_resp(c, 200, "CampaignId\tClicks\tCost\n11\t3\t7500000\n")
    end)

    assert {:ok, %{sync_paid_leads: 1, sync_at: at}} = Landing.Yandex.refresh()
    insert.("late", "cpc", "11")
    Req.Test.stub(Bastion.Http, fn c -> Plug.Conn.send_resp(c, 403, "denied") end)
    assert {:error, _} = Landing.Yandex.refresh()
    assert %{sync_paid_leads: 1, sync_at: ^at} = Landing.settings()
    {:ok, _, html} = live(init_test_session(conn, %{"admin" => "admin"}), "/landing/advertising")
    assert html =~ "HTTP 403"
    assert html =~ "Последнее успешное обновление"
    assert html =~ "RUB"
    assert length(Regex.scan(~r/7[.]50/, html)) == 2
  end
end
