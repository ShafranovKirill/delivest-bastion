defmodule BastionWeb.ErrorHTML do
  @moduledoc "User-facing HTML error pages."
  use BastionWeb, :html

  alias BastionWeb.SessionHTML

  def render("404.html", _assigns) do
    page("404", "Страница не найдена", "Проверьте адрес или вернитесь к обзору.")
  end

  def render("500.html", _assigns) do
    page("500", "Ошибка на сервере", "Вернитесь к обзору и попробуйте ещё раз.")
  end

  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)

  defp page(status, title, description) do
    Layouts.root(%{
      page_title: title,
      inner_content: content(%{status: status, title: title, description: description})
    })
  end

  defp content(assigns) do
    ~H"""
    <SessionHTML.auth_shell flash={%{}}>
      <div class="space-y-2">
        <p class="text-sm text-base-content/60">{@status}</p>
        <h1 class="text-xl font-semibold tracking-tight">{@title}</h1>
        <p class="text-sm text-base-content/70">{@description}</p>
      </div>
      <.link href={~p"/"} class="bs-button bs-button-primary w-full">На обзор</.link>
    </SessionHTML.auth_shell>
    """
  end
end
