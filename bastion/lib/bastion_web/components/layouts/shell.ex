defmodule BastionWeb.Shell do
  @moduledoc """
  The admin shell of Bastion: the sidebar, the header and the profile menu.

  The geometry, the breakpoints and the behaviour follow the Delivest staff app, which
  itself was built on satnaing/shadcn-admin (MIT). Only the menu content and the naming
  are Bastion's.
  """

  use BastionWeb, :html

  @nav [
    %{id: :overview, label: "Обзор", path: "/", icon: "hero-home"},
    %{
      id: :franchises,
      label: "Франшизы",
      path: "/instances",
      icon: "hero-building-storefront"
    },
    %{
      id: :servers,
      label: "Серверы",
      path: "/nodes",
      icon: "hero-server-stack",
      pages: [:servers]
    },
    %{id: :domains, label: "Домены", path: "/domains", icon: "hero-globe-alt"},
    %{
      id: :operations,
      label: "Операции",
      path: "/operations",
      icon: "hero-clipboard-document-list"
    },
    %{id: :landing, label: "Лендинг", path: "/landing", icon: "hero-megaphone"}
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
  defp segment_section("nodes"), do: "/nodes"
  defp segment_section("domains"), do: "/domains"
  defp segment_section("operations"), do: "/operations"
  defp segment_section("landing"), do: "/landing"
  defp segment_section(_), do: "/"

  attr :title, :string, required: true
  attr :admin, :string, default: nil
  attr :current_path, :string, default: "/"
  slot :inner_block, required: true

  def shell(assigns) do
    assigns = assign(assigns, :nav, @nav)

    ~H"""
    <div class="foundation-shell min-h-screen bg-base-200 text-base-content">
      <aside
        id="main-sidebar"
        class="staff-sidebar fixed z-50 flex flex-col transition-[width] duration-300"
      >
        <div class="shrink-0 space-y-3 p-2">
          <div id="sidebar-top-row" class="flex items-center justify-between gap-1">
            <.link
              id="sidebar-home"
              href={~p"/"}
              title="Бастион"
              aria-label="Бастион"
              class="flex shrink-0 items-center gap-2 rounded-field p-1 hover:bg-base-200"
            >
              <img src={~p"/icons/icon.svg"} alt="" class="size-6 shrink-0" />
              <span class="staff-sidebar-label truncate text-sm font-semibold">Бастион</span>
            </.link>
          </div>
        </div>

        <nav class="min-h-0 flex-1 overflow-y-auto overflow-x-hidden overscroll-contain px-2 py-3 [scrollbar-width:thin]">
          <div id="nav-section-main" class="flex flex-col gap-1 pb-3">
            <.link
              :for={item <- @nav}
              id={"sidebar-nav-#{item.id}"}
              navigate={item.path}
              title={item.label}
              aria-current={section(@current_path) == item.path && "page"}
              class={[
                "staff-sidebar-nav-link flex w-full min-w-0 items-center gap-2 overflow-hidden rounded-field px-2.5 py-2 text-[13px] font-medium text-base-content/70 hover:bg-base-200/70 hover:text-base-content"
              ]}
            >
              <.icon name={item.icon} class="size-5 shrink-0" />
              <span class="staff-sidebar-label min-w-0 flex-1 truncate">{item.label}</span>
            </.link>
          </div>
        </nav>

        <div :if={@admin} class="staff-sidebar-footer shrink-0 space-y-2 border-t border-base-300 p-2">
          <div class="flex items-center justify-between gap-2 px-1">
            <.theme_toggle />
            <button
              id="push-toggle"
              type="button"
              class="staff-sidebar-notifications btn btn-ghost btn-square"
              phx-hook="PushToggle"
              phx-update="ignore"
              data-key={Bastion.Push.public_key()}
              title="Включить уведомления на этом устройстве"
            >
              <span data-off><.icon name="hero-bell-slash" class="size-5" /></span>
              <span data-on hidden><.icon name="hero-bell-alert" class="size-5" /></span>
            </button>
          </div>
          <.profile_menu admin={@admin} />
        </div>
      </aside>

      <div
        id="staff-sidebar-overlay"
        class="staff-sidebar-overlay fixed inset-0 z-40 bg-black/30"
        phx-click={JS.dispatch("sidebar:toggle-open")}
        aria-hidden="true"
      >
      </div>

      <div class="staff-shell-content flex min-h-screen flex-col transition-[margin] duration-300">
        <header
          id="staff-header"
          class="staff-header fixed inset-x-0 top-0 z-30 flex h-14 items-center gap-2 px-3 lg:pl-6"
        >
          <div id="staff-header-sidebar-controls" class="flex shrink-0 items-center gap-1">
            <button
              id="header-sidebar-toggle"
              type="button"
              data-sidebar-toggle
              phx-click={JS.dispatch("sidebar:toggle")}
              data-expand-label="Открыть меню"
              data-collapse-label="Свернуть меню"
              aria-controls="main-sidebar"
              aria-expanded="false"
              aria-label="Открыть меню"
              title="Открыть меню"
              class="btn btn-ghost btn-square h-8 min-h-8 w-8 shrink-0 rounded-field border border-base-300 hover:bg-base-200"
            >
              <svg
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                stroke-width="1.5"
                aria-hidden="true"
                class="size-5"
              >
                <rect x="3" y="4.5" width="18" height="15" rx="2" />
                <path d="M9 4.5v15" />
              </svg>
            </button>
          </div>
          <h1 class="min-w-0 truncate text-base font-semibold">{@title}</h1>
        </header>

        <main class="min-w-0 flex-1 p-4 sm:p-6">
          <div class="w-full space-y-6">
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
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
        type="button"
        data-profile-trigger
        aria-haspopup="true"
        aria-controls="staff-profile-menu"
        aria-expanded="false"
        aria-label={"Профиль: #{@admin}"}
        title={@admin}
        class="staff-profile-trigger flex w-full min-w-0 items-center gap-2 rounded-field p-1 text-left hover:bg-base-200 aria-expanded:bg-base-200"
      >
        <span class="flex size-8 shrink-0 items-center justify-center rounded-field bg-primary text-sm font-bold text-primary-content">
          {@initial}
        </span>
        <span class="staff-sidebar-label min-w-0 flex-1">
          <span class="block truncate text-sm font-semibold leading-tight">{@admin}</span>
          <span class="block truncate text-xs text-base-content/60">Администратор</span>
        </span>
        <.icon
          name="hero-chevron-right"
          class="staff-sidebar-label staff-profile-chevron size-4 shrink-0 text-base-content/55"
        />
      </button>

      <ul
        id="staff-profile-menu"
        data-profile-menu
        hidden
        class="staff-profile-menu menu rounded-box p-2"
      >
        <li>
          <.link
            href={~p"/logout"}
            method="delete"
            class="font-medium text-error hover:bg-error/10"
          >
            Выйти
          </.link>
        </li>
        <li class="border-t border-base-300 px-3 pt-2 text-xs font-mono text-base-content/40">
          v{Application.get_env(:bastion, :version, "dev")}
        </li>
      </ul>
    </div>
    """
  end

  @doc "A compact theme switch for the sidebar and sign-in page."
  def theme_toggle(assigns) do
    ~H"""
    <div class="flex items-center gap-0.5 rounded-field border border-base-300 bg-base-100 p-0.5">
      <.theme_button theme="light" icon="hero-sun" label="Светлая тема" />
      <.theme_button theme="dark" icon="hero-moon" label="Тёмная тема" />
      <.theme_button theme="system" icon="hero-computer-desktop" label="Как в системе" />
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
      class="btn btn-ghost btn-sm btn-square h-8 min-h-8 w-8"
    >
      <.icon name={@icon} class="size-4" />
    </button>
    """
  end
end
