defmodule BastionWeb.ErrorHTMLTest do
  use BastionWeb.ConnCase, async: true

  import Phoenix.Template, only: [render_to_string: 4]

  test "renders the localized 404 with a route back to the overview", %{conn: conn} do
    document =
      conn
      |> get("/unknown-stage-one-page")
      |> html_response(404)
      |> LazyHTML.from_document()

    assert document |> LazyHTML.query("html[lang=ru] h1") |> LazyHTML.text() ==
             "Страница не найдена"

    assert document |> LazyHTML.query("a[href='/']") |> LazyHTML.text() == "На обзор"
  end

  test "renders the localized 500 without exposing exception details" do
    document =
      BastionWeb.ErrorHTML
      |> render_to_string("500", "html", reason: RuntimeError.exception("internal detail"))
      |> LazyHTML.from_document()

    assert document |> LazyHTML.query("h1") |> LazyHTML.text() == "Ошибка на сервере"
    refute LazyHTML.text(document) =~ "internal detail"
  end
end
