defmodule BastionWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use BastionWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_admin, :string, default: nil
  attr :page_title, :string, default: nil
  attr :current_path, :string, default: nil
  attr :group_title, :string, default: nil
  slot :compact_actions

  slot :back_link do
    attr :patch, :boolean
    attr :to, :string, required: true
    attr :label, :string, required: true
  end

  slot :title_content
  slot :action
  slot :navigation
  attr :section_path, :string, default: nil

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :current_path, path_for(assigns))

    ~H"""
    <BastionWeb.Shell.shell
      title={@page_title || "Бастион"}
      admin={@current_admin}
      current_path={@current_path}
      group_title={@group_title}
      section_path={@section_path}
    >
      <:compact_actions :if={@compact_actions != []}>
        {render_slot(@compact_actions)}
      </:compact_actions>
      <:back_link :for={back <- @back_link} patch={back[:patch]} to={back.to} label={back.label} />
      <:title_content :if={@title_content != []}>{render_slot(@title_content)}</:title_content>
      <:action :if={@action != []}>{render_slot(@action)}</:action>
      <:navigation :let={location} :if={@navigation != []}>
        {render_slot(@navigation, location)}
      </:navigation>
      {render_slot(@inner_block)}
    </BastionWeb.Shell.shell>
    <.flash_group flash={@flash} />
    """
  end

  defp path_for(assigns) do
    assigns[:current_path] ||
      case assigns[:conn] do
        %Plug.Conn{request_path: path} -> path
        _ -> "/"
      end
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      class="bs-toaster"
      aria-live="polite"
      phx-hook="ShadcnToast"
      data-widgets-url={~p"/assets/js/widgets.js"}
    >
      <div id={"#{@id}-widget"} data-toast-mount phx-update="ignore"></div>
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="Нет соединения с интернетом"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Пробуем переподключиться
        <.icon name="refresh-cw" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Что-то пошло не так"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Пробуем переподключиться
        <.icon name="refresh-cw" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <BastionWeb.Shell.theme_toggle />
    """
  end
end
