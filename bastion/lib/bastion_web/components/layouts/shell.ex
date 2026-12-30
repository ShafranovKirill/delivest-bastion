defmodule BastionWeb.Shell do
  @moduledoc """
  The admin shell of Bastion: the sidebar, the header and the profile menu.

  The geometry, the breakpoints and the behaviour follow the Delivest staff app, which
  itself was built on satnaing/shadcn-admin (MIT). Only the menu content and the naming
  are Bastion's.
  """

  use BastionWeb, :html

  @nav [
    %{id: :overview, label: "Обзор", path: "/", icon: "house"},
    %{
      id: :franchises,
      label: "Франшизы",
      path: "/instances",
      icon: "store"
    },
    %{
      id: :servers,
      label: "Ноды",
      path: "/nodes",
      icon: "server",
      pages: [:servers]
    },
    %{id: :monitoring, label: "Мониторинг", path: "/monitoring", icon: "monitor"},
    %{id: :domains, label: "Домены", path: "/domains", icon: "globe"},
    %{
      id: :operations,
      label: "Операции",
      path: "/operations",
      icon: "clipboard-list"
    },
    %{id: :landing, label: "Лендинг", path: "/landing", icon: "megaphone"},
    %{id: :leads, label: "Заявки", path: "/leads", icon: "folder-open"},
    %{id: :settings, label: "Настройки", path: "/settings/s3", icon: "settings"}
  ]

  @doc "The navigation section a route belongs to."
  def section(%URI{path: path}), do: section(path)

  def section(path) when is_binary(path) do
    case Path.split(path) do
      ["/", segment | _] -> segment_section(segment)
      _ -> "/"
    end
  end

  def section(_), do: "/"

  defp segment_section(""), do: "/"
  defp segment_section("instances"), do: "/instances"
  defp segment_section("monitoring"), do: "/monitoring"
  defp segment_section("nodes"), do: "/nodes"
  defp segment_section("domains"), do: "/domains"
  defp segment_section("operations"), do: "/operations"
  defp segment_section("landing"), do: "/landing"
  defp segment_section("leads"), do: "/leads"
  defp segment_section("settings"), do: "/settings/s3"
  defp segment_section(_), do: "/"

  def navigation, do: @nav

  attr :title, :string, required: true
  attr :admin, :string, default: nil
  attr :current_path, :string, default: "/"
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
  slot :inner_block, required: true

  def shell(assigns) do
    section = section(assigns.current_path)

    parent = Enum.find(@nav, &(&1.path == section))

    back =
      case assigns.back_link do
        [link | _] ->
          link

        [] when section != assigns.current_path ->
          %{to: assigns.section_path || section, label: parent.label}

        [] ->
          nil
      end

    assigns = assign(assigns, nav: @nav, back: back)

    ~H"""
    <div class="foundation-shell min-h-screen bg-base-200 text-base-content">
      <aside
        id="main-sidebar"
        aria-label="Главное меню"
        class="staff-sidebar fixed z-50 flex flex-col"
        data-slot="sidebar"
      >
        <div class="shrink-0 px-3 py-2.5">
          <div id="sidebar-top-row" class="flex items-center justify-between gap-1">
            <.link
              id="sidebar-home"
              navigate={~p"/"}
              title="Бастион"
              aria-label="Бастион"
              class="flex shrink-0 items-center gap-2 rounded-field p-1 hover:bg-base-200"
            >
              <img src={~p"/icons/icon.svg"} alt="" class="size-6 shrink-0" />
              <span class="staff-sidebar-label truncate text-sm font-semibold">Бастион</span>
            </.link>
            <button
              type="button"
              class="bs-icon-button staff-sidebar-close"
              data-sidebar-action
              aria-label="Закрыть меню"
            >
              <.icon name="x" class="size-4" />
            </button>
          </div>
        </div>

        <nav
          aria-label="Разделы"
          class="min-h-0 flex-1 overflow-y-auto overflow-x-hidden overscroll-contain px-2 py-3 [scrollbar-width:thin]"
        >
          <div id="nav-section-main" class="flex flex-col gap-1 pb-3">
            <div :for={item <- @nav}>
              <.link
                id={"sidebar-nav-#{item.id}"}
                navigate={item.path}
                title={item.label}
                aria-current={
                  section(@current_path) == item.path &&
                    if(@navigation == [], do: "page", else: "location")
                }
                class={[
                  "staff-sidebar-nav-link flex w-full min-w-0 items-center gap-2 overflow-hidden rounded-md px-2 py-1.5 text-sm font-medium hover:bg-base-200/70 hover:text-base-content"
                ]}
              >
                <.icon name={item.icon} class="size-4 shrink-0" />
                <span class="staff-sidebar-label min-w-0 flex-1 truncate">{item.label}</span>
              </.link>
              <div
                :if={@navigation != [] and item.path == section(@current_path)}
                class="staff-group-links"
              >
                {render_slot(@navigation, :sidebar)}
              </div>
            </div>
          </div>
        </nav>

        <div :if={@admin} class="staff-sidebar-footer shrink-0 space-y-2 border-t border-base-300 p-2">
          <.profile_menu admin={@admin} />
        </div>
      </aside>

      <div
        id="staff-sidebar-overlay"
        class="staff-sidebar-overlay fixed inset-0 z-40 "
        data-sidebar-dismiss
        aria-hidden="true"
      >
      </div>

      <div class="staff-shell-content flex min-h-screen flex-col transition-[margin] duration-300">
        <header
          id="staff-header"
          class="staff-header fixed inset-x-0 top-0 z-30 flex items-center gap-2 px-3 lg:px-4"
        >
          <div id="staff-header-sidebar-controls" class="flex shrink-0 items-center gap-1">
            <button
              id="header-sidebar-toggle"
              type="button"
              data-sidebar-toggle
              data-sidebar-action
              data-expand-label="Открыть меню"
              data-collapse-label="Свернуть меню"
              aria-controls="main-sidebar"
              aria-expanded="false"
              aria-label="Открыть меню"
              title="Открыть меню"
              class="bs-icon-button"
            >
              <.icon name="panel-left" class="size-4" />
            </button>
            {render_slot(@compact_actions)}
          </div>
          <.link
            :if={@back}
            id="staff-header-back"
            navigate={!@back[:patch] && @back.to}
            patch={@back[:patch] && @back.to}
            class="bs-icon-button"
            aria-label={"Назад — #{@back.label}"}
            title={@back.label}
          >
            <.icon name="arrow-left" />
            <span class="sr-only">{@back.label}</span>
          </.link>
          <h1 id="staff-header-page-title" class="min-w-0 flex-1 truncate">
            <span :if={@group_title && @navigation != []} class="staff-title-group">{@group_title}</span>
            <span class="staff-title-page">{if @title_content == [],
              do: @title,
              else: render_slot(@title_content)}</span>
          </h1>
          <button
            :if={@admin}
            id="command-trigger"
            type="button"
            class="bs-icon-button"
            data-open-dialog="bastion-command"
            aria-label="Поиск по Бастиону"
            title="Поиск (Ctrl K)"
            aria-haspopup="dialog"
          >
            <.icon name="search" />
          </button>
          <div :if={@action != []} id="staff-header-page-actions" class="flex items-center gap-2">
            {render_slot(@action)}
          </div>
        </header>
        <div :if={@navigation != []} id="staff-header-navigation">
          {render_slot(@navigation, :header)}
        </div>

        <main class="min-w-0 flex-1 p-4 sm:p-6">
          <div class="w-full space-y-4">
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
      <dialog
        :if={@admin}
        id="bastion-command"
        data-return-focus="command-trigger"
        phx-mounted={JS.ignore_attributes("open")}
        class="bs-dialog bs-command"
        aria-labelledby="command-title"
        data-slot="dialog-content"
      >
        <div class="bs-dialog-heading">
          <h2 id="command-title">Поиск по Бастиону</h2>
          <.close_dialog />
        </div>
        <div
          id="command-panel"
          data-search-url={~p"/command/search"}
          data-widgets-url={~p"/assets/js/widgets.js"}
          phx-update="ignore"
        >
          <input
            id="command-query"
            type="search"
            autocomplete="off"
            class="bs-input"
            aria-label="Раздел, франшиза, сервер или домен"
            placeholder="Раздел, франшиза, сервер или домен"
            autofocus
          />
          <div
            id="command-results"
            class="bs-command-results"
            aria-label="Результаты поиска"
          >
            <a :for={item <- @nav} href={item.path} data-command-section class="bs-command-option">{item.label}</a>
          </div>
          <p id="command-status" class="bs-command-status" role="status" hidden></p>
        </div>
        <div id="command-widget" phx-update="ignore"></div>
        <.connection_note />
      </dialog>
    </div>
    """
  end

  attr :admin, :string, required: true

  def profile_menu(assigns) do
    initial = assigns.admin |> String.first() |> String.upcase()
    assigns = assign(assigns, :initial, initial)

    ~H"""
    <div id="staff-profile" class="staff-profile relative min-w-0 flex-1">
      <button
        id="staff-profile-trigger"
        phx-mounted={JS.ignore_attributes("aria-expanded")}
        type="button"
        data-profile-trigger
        aria-haspopup="dialog"
        aria-controls="staff-profile-menu"
        aria-expanded="false"
        aria-label={"Профиль: #{@admin}"}
        title={@admin}
        class="staff-profile-trigger flex w-full min-w-0 items-center gap-2 rounded-field p-1 text-left hover:bg-base-200 aria-expanded:bg-base-200"
      >
        <span class="flex size-8 shrink-0 items-center justify-center rounded-md bg-primary text-sm font-bold text-primary-content">
          {@initial}
        </span>
        <span class="staff-sidebar-label min-w-0 flex-1">
          <span class="block truncate text-sm font-semibold leading-tight">{@admin}</span>
          <span class="block truncate text-xs text-base-content/60">Администратор</span>
        </span>
        <.icon
          name="chevrons-up-down"
          class="staff-sidebar-label staff-profile-chevron size-4 shrink-0 text-base-content/55"
        />
      </button>

      <div
        id="staff-profile-menu"
        phx-mounted={JS.ignore_attributes("hidden")}
        data-profile-menu
        hidden
        role="dialog"
        aria-label="Настройки профиля"
        class="staff-profile-menu bs-menu"
        data-slot="dropdown-menu-content"
      >
        <p class="bs-menu-label truncate">{@admin}</p>
        <.theme_toggle />
        <button
          id="push-toggle"
          type="button"
          class="bs-menu-item"
          phx-hook="PushToggle"
          phx-update="ignore"
          data-key={Bastion.Push.public_key()}
          aria-pressed="false"
        >
          <span data-off><.icon name="bell-off" /></span>
          <span data-on hidden><.icon name="bell-ring" /></span>
          <span>Уведомления браузера</span>
          <span data-push-status class="bs-push-status" role="status" hidden></span>
        </button>
        <.link href={~p"/logout"} method="delete" class="bs-menu-item bs-danger">
          <.icon name="log-out" /> Выйти
        </.link>
        <p class="bs-menu-label font-mono">v{Application.get_env(:bastion, :version, "dev")}</p>
      </div>
    </div>
    """
  end

  @doc "A compact theme switch for the sidebar and sign-in page."
  def theme_toggle(assigns) do
    ~H"""
    <div class="bs-theme-toggle" role="group" aria-label="Цветовая тема">
      <.theme_button theme="light" icon="sun" label="Светлая тема" />
      <.theme_button theme="dark" icon="moon" label="Тёмная тема" />
      <.theme_button theme="system" icon="monitor" label="Как в системе" />
    </div>
    """
  end

  attr :theme, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true

  defp theme_button(assigns) do
    ~H"""
    <button
      type="button"
      data-phx-theme={@theme}
      title={@label}
      aria-label={@label}
      aria-pressed="false"
      class="bs-icon-button"
    >
      <.icon name={@icon} class="size-4" />
    </button>
    """
  end

  def connection_note(assigns) do
    ~H"""
    <p class="bs-connection-note bs-alert bs-danger" role="status">
      <.icon name="wifi-off" class="size-4 shrink-0" /> Переподключаемся…
    </p>
    """
  end

  def close_dialog(assigns) do
    ~H"""
    <button
      type="button"
      class="bs-icon-button shrink-0"
      data-close-dialog
      aria-label="Закрыть"
    >
      <.icon name="x" class="size-4" />
    </button>
    """
  end
end
