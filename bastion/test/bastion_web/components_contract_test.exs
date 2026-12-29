defmodule BastionWeb.ComponentsContractTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  import Phoenix.Component
  import BastionWeb.CoreComponents
  alias BastionWeb.Shared.Page

  defp sample(assigns) do
    ~H"""
    <.data_table
      id="sample"
      base="/nodes"
      result={@result}
      empty="Пусто"
      loading={@loading}
      error={@error}
    >
      <:heading>
        <th>Название</th>
      </:heading>
      <:row :let={items}>
        <tr :for={{name, id} <- items}>
          <td>{name} {id}</td>
        </tr>
      </:row>
    </.data_table>
    """
  end

  defp table(result, opts \\ []) do
    render_component(&sample/1,
      result: result,
      loading: opts[:loading] || false,
      error: opts[:error]
    )
  end

  test "filtered totals, footer threshold, clamping, stable ties and sizes" do
    for n <- [0, 1, 19, 20, 21, 50, 51], size <- [20, 50, 100] do
      rows = [{"Другая", 0} | for(i <- 1..n//1, do: {"Север", i})]
      params = Page.params(%{"size" => to_string(size), "q" => "сЕВ"})
      first = Page.select(Enum.reverse(rows), params, &Function.identity/1)
      assert first.total == n
      assert length(first.items) == min(size, n)
      html = table(first)
      assert html =~ "data-pagination" == n > 20
      assert html =~ "Следующая страница" == n > size
      assert html =~ "Ничего не найдено" == (n == 0)

      assert Enum.flat_map(1..first.pages, fn page ->
               Page.select(rows, %{params | page: page}, &Function.identity/1).items
             end) == tl(rows)

      assert Page.select(rows, %{params | page: 999}, &Function.identity/1).page == first.pages
    end
  end

  test "loading and error hide stale data, busy links cannot navigate" do
    result = Page.select([], Page.params(%{}), &Function.identity/1)
    assert table(result, loading: true) =~ "bs-skeleton"
    assert table(result, error: "Ошибка") =~ ~s(role="alert")
    refute table(result, error: "Ошибка") =~ "<table"
    assigns = %{}

    html =
      rendered_to_string(~H"""
      <.button busy navigate="/nodes">Открыть</.button>
      """)

    assert html =~ "disabled"
    refute html =~ "href="
  end

  defp controls(css) do
    for [_, selector, body] <- Regex.scan(~r/([^{}]+)\{([^{}]*)\}/, css),
        selector =~ ~r/\.bs-(?:button|icon-button|input|infra-table)\b/,
        item <- String.split(body, ";"),
        item =~ ~r/(?:height|width|padding[\w-]*|radius|font-size)\s*:/ do
      String.replace(String.trim(selector) <> " " <> String.trim(item), ~r/\s+/, " ")
    end
  end

  defp variants(source) do
    Regex.scan(~r/\bbs-button[\w-]*|variant\s*=\s*"ghost"|def\s+\w*button\(assigns\)/, source)
    |> List.flatten()
  end

  defp colors(source), do: Regex.scan(~r/#[\da-fA-F]{3,8}\b|\b(?:rgba?|hsla?|oklch)\(/i, source)

  test "negative control detects manual variants, colors and size drift" do
    bad = ".bs-button-copy {color: #fff; height: 37px}"
    assert colors(bad) == [["#fff"]]
    assert variants(bad) == ["bs-button-copy"]
    assert controls(bad) == [".bs-button-copy height: 37px"]
    assert variants(~s(<.button variant="ghost"/>)) == [~s(variant="ghost")]
  end

  test "no local variants, colors or divergent controls" do
    for path <-
          Path.wildcard("lib/bastion_web/**/*.{ex,heex}") ++ Path.wildcard("assets/css/**/*.css"),
        path != "assets/css/theme.css" do
      source = File.read!(path)
      assert colors(source) == [], path

      case Path.basename(path) do
        "shell.css" ->
          assert variants(source) == []

          assert controls(source) ==
                   File.read!("test/shell_controls.txt") |> String.split("\n", trim: true)

        "shadcn.css" ->
          assert controls(source) ==
                   File.read!("test/controls.txt") |> String.split("\n", trim: true)

          for variant <- ~w(primary outline danger) do
            assert length(Regex.scan(~r/\.bs-button-#{variant}\s*\{/, source)) == 1
          end

          assert Regex.scan(~r/\.bs-button-(\w+)/, source, capture: :all_but_first)
                 |> List.flatten()
                 |> Enum.uniq()
                 |> Enum.sort() == ~w(danger outline primary)

        "core_components.ex" ->
          assert variants(source) == [
                   "def button(assigns)",
                   "bs-button-outline",
                   "bs-button",
                   "bs-button-"
                 ]

        "snapshots_panel.ex" ->
          assert variants(source) == ["bs-button", "bs-button-outline"]
          assert source =~ ~s(<label class="bs-button bs-button-outline bs-file-picker">)

        _ ->
          assert variants(source) == [], path
          assert controls(source) == [], path
      end
    end
  end
end
