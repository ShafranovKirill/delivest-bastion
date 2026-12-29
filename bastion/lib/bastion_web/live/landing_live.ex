defmodule BastionWeb.LandingLive do
  use BastionWeb, :live_view

  alias Bastion.Landing
  alias Bastion.Landing.{Settings, Yandex, Reports, Source}
  alias BastionWeb.Shared.Page

  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @tabs [
    {"overview", "Обзор"},
    {"sources", "Источники"},
    {"visits", "Визиты"},
    {"advertising", "Реклама"},
    {"settings", "Настройки"}
  ]
  @periods [{"today", "Сегодня"}, {"7", "7 дней"}, {"30", "30 дней"}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(30_000, :refresh_landing)

    {:ok,
     assign(socket,
       page_title: "Лендинг",
       tabs: @tabs,
       refreshing: false,
       form: nil
     )}
  end

  @impl true
  def handle_params(%{"tab" => "leads"} = params, _, socket) do
    {:noreply, push_navigate(socket, to: BastionWeb.LeadLive.legacy(params), replace: true)}
  end

  def handle_params(%{"tab" => "settings"} = params, _, socket) do
    {:noreply, push_patch(socket, to: landing_path("settings", period(params)), replace: true)}
  end

  def handle_params(params, _uri, socket) do
    tab =
      if socket.assigns.live_action == :index,
        do: "overview",
        else: to_string(socket.assigns.live_action)

    period = period(params)

    {:noreply,
     socket
     |> assign(
       tab: tab,
       period: period,
       page: Page.params(params),
       base: landing_path(tab, period)
     )
     |> load()}
  end

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"] do
    {:noreply,
     push_patch(socket, to: Page.change(socket.assigns.base, socket.assigns.page, event, params))}
  end

  def handle_event("edit_settings", %{"settings" => params}, socket) do
    {:noreply, settings_form(socket, settings_changeset(socket, params), params)}
  end

  def handle_event("save", %{"settings" => params}, socket) do
    case Landing.update_settings(normalize_settings(params)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(form: nil)
         |> put_flash(:info, "Настройки сохранены")
         |> push_event("landing-settings-saved", %{})
         |> load()}

      {:error, changeset} ->
        {:noreply, settings_form(socket, changeset, params)}
    end
  end

  def handle_event("refresh", _, %{assigns: %{refreshing: true}} = socket),
    do: {:noreply, socket}

  def handle_event("refresh", _, socket) do
    {:noreply,
     socket
     |> assign(refreshing: true)
     |> start_async(:yandex_refresh, fn -> Yandex.refresh() end)}
  end

  @impl true
  def handle_info(:refresh_landing, socket),
    do: {:noreply, if(socket.assigns.tab in ~w(overview), do: load(socket), else: socket)}

  @impl true
  def handle_async(:yandex_refresh, result, socket) do
    {kind, message} =
      case result do
        {:ok, {:ok, _}} ->
          {:info, "Данные Яндекса обновлены"}

        {:ok, {:error, :direct_pending}} ->
          {:info, "Отчёт Директа готовится. Повторите обновление позже"}

        _ ->
          {:error, "Не удалось обновить данные Яндекса"}
      end

    {:noreply, socket |> assign(refreshing: false) |> put_flash(kind, message) |> load()}
  end

  defp load(%{assigns: %{tab: "settings"}} = socket) do
    settings = Landing.settings()

    socket = assign(socket, :settings, settings)

    if socket.assigns.form do
      socket
    else
      settings_form(socket, Settings.changeset(settings, %{}), %{})
    end
  end

  defp load(%{assigns: %{tab: "overview", period: period}} = socket),
    do: assign(socket, settings: Landing.settings(), summary: Landing.summary(period))

  defp load(%{assigns: %{tab: "sources", period: period, page: page}} = socket) do
    result = Page.select(Reports.sources(period), page, &{&1.source, &1.source})
    assign(socket, settings: Landing.settings(), result: result)
  end

  defp load(%{assigns: %{tab: "visits", period: period, page: page}} = socket) do
    settings = Landing.settings()
    result = if settings.tracking_enabled, do: Page.query(Reports.visits(period, page), page)
    assign(socket, settings: settings, result: result)
  end

  defp load(%{assigns: %{tab: "advertising"}} = socket) do
    settings = Landing.settings()

    assign(socket, settings: settings)
  end

  defp settings_changeset(socket, params) do
    Settings.changeset(
      socket.assigns.settings,
      params |> Map.delete("new_yandex_token") |> normalize_settings()
    )
  end

  defp settings_form(socket, changeset, params) do
    # Keep validation feedback without retaining the replacement token.
    changeset = Ecto.Changeset.delete_change(changeset, :yandex_token)
    changeset = %{changeset | params: Map.drop(changeset.params || %{}, ["yandex_token"])}
    form = to_form(changeset, as: :settings)

    campaigns =
      params["direct_campaign_ids"] ||
        Enum.join(socket.assigns.settings.direct_campaign_ids, ", ")

    chats =
      params["telegram_chat_ids"] || Enum.join(socket.assigns.settings.telegram_chat_ids, ", ")

    assign(socket, form: form, campaigns: campaigns, chats: chats)
  end

  defp period(%{"period" => p}) when p in ~w(today 7 30), do: p
  defp period(_), do: "7"

  defp landing_path(tab, period) do
    path = if tab == "overview", do: "/landing", else: "/landing/" <> tab
    if period == "7" and tab != "links", do: path, else: path <> "?period=" <> period
  end

  defp leads(period, filters),
    do: "/leads?" <> URI.encode_query(Map.put(filters, :period, period))

  defp measured(true, n), do: n
  defp measured(false, _), do: "—"

  defp normalize_settings(params) do
    params
    |> Map.update("direct_campaign_ids", [], &ids/1)
    |> Map.update("telegram_chat_ids", [], &strings/1)
  end

  defp ids(value),
    do:
      value
      |> strings()
      |> Enum.map(fn s ->
        case Integer.parse(s) do
          {i, ""} -> i
          _ -> 0
        end
      end)

  defp strings(value) when is_binary(value),
    do: value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp strings(value) when is_list(value), do: value
  defp strings(_), do: []

  defp local_time(time),
    do: Calendar.strftime(DateTime.add(time, 3 * 3600), "%d.%m.%Y %H:%M") <> " МСК"

  defp money(value), do: :erlang.float_to_binary(value, decimals: 2)

  defp spend(nil), do: "Нет данных"
  defp spend(micros), do: money(micros / 1_000_000)

  defp cost_per_lead(nil, _), do: "Нет данных"
  defp cost_per_lead(_, count) when count in [nil, 0], do: "Нет данных"
  defp cost_per_lead(micros, count), do: money(micros / 1_000_000 / count)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={elem(List.keyfind(@tabs, @tab, 0), 1)}
      group_title={@page_title}
      current_path="/landing"
    >
      <:navigation :let={location}>
        <.landing_navigation tab={@tab} period={@period} location={location} />
      </:navigation>
      <div class="bs-infra-page">
        <div :if={@tab in ~w(overview sources visits)} class="grid gap-2">
          <.period_links path={fn p -> landing_path(@tab, p) end} period={@period} />
          <p class="bs-infra-muted text-sm">
            Время московское (МСК). Новый визит после 30 минут бездействия.
          </p>
          <p :if={!@settings.tracking_enabled}>Счётчик выключен. Измерения недоступны.</p>
        </div>
        <section :if={@tab == "overview"} id="landing-overview" class="bs-infra-page">
          <dl class="bs-landing-metrics">
            <.metric
              label="Просмотры"
              value={measured(@settings.tracking_enabled, @summary.views)}
            />
            <.metric
              label="Визиты"
              value={measured(@settings.tracking_enabled, @summary.sessions)}
            />
            <.metric label="Заявки" value={@summary.leads} to={leads(@period, %{})} />
            <.metric
              label="Конверсия визитов"
              value={measured(@settings.tracking_enabled, @summary.conversion)}
            />
          </dl>
          <section :if={@settings.tracking_enabled} class="bs-infra-card bs-infra-section grid gap-3">
            <h2>Динамика трафика по дням</h2>
            <p :if={@summary.days == []}>За выбранный период просмотров нет.</p>
            <dl class="grid gap-2">
              <div
                :for={{date, views, visits} <- @summary.days}
                class="flex flex-wrap justify-between gap-2 tabular-nums"
              >
                <dt>{Calendar.strftime(date, "%d.%m")}</dt><dd>
                  Просмотры · {views}Визиты · {visits}
                </dd>
              </div>
            </dl>
            <.link class="bs-link" patch={landing_path("sources", @period)}>Все источники</.link>
          </section>
        </section>

        <section :if={@tab in ~w(sources visits) && @result} class="bs-infra-card">
          <.data_table
            id={"landing-#{@tab}"}
            base={@base}
            result={@result}
            chronological={@tab == "visits"}
            empty="Нет данных за выбранный период"
          >
            <:heading>
              <th :if={@tab == "visits"}>Начало в периоде</th><th>Источник</th>
              <th class="text-right">Просмотры</th><th :if={@tab == "sources"} class="text-right">
                Визиты
              </th>
              <th class="text-right">Заявки</th><th :if={@tab == "sources"} class="text-right">
                Конверсия
              </th>
            </:heading>
            <:row :let={items}>
              <tr :for={row <- items} class="tabular-nums">
                <td :if={@tab == "visits"} data-label="Начало">
                  {local_time(row.time)} · №{row.id}
                </td>
                <td class="break-all">
                  {if @tab == "sources", do: row.source, else: Source.label(row)}
                </td>
                <td data-label="Просмотры" class="text-right">
                  {measured(@settings.tracking_enabled, row.views)}
                </td>
                <td :if={@tab == "sources"} data-label="Визиты" class="text-right">
                  {measured(@settings.tracking_enabled, row.sessions)}
                </td>
                <td data-label="Заявки" class="text-right">
                  <.link
                    class="bs-link underline"
                    navigate={
                      leads(
                        @period,
                        if(@tab == "sources", do: %{source: row.source}, else: %{visit: row.id})
                      )
                    }
                  >{row.leads}</.link>
                </td>
                <td :if={@tab == "sources"} data-label="Конверсия" class="text-right">
                  {measured(@settings.tracking_enabled, row.conversion)}
                </td>
              </tr>
            </:row>
          </.data_table>
        </section>
        <section :if={@tab == "advertising"} id="landing-advertising">
          <section class="bs-infra-card bs-infra-section space-y-3" aria-busy={to_string(@refreshing)}>
            <div class="bs-infra-toolbar">
              <h2 class="font-semibold">Яндекс Метрика и Директ</h2>
              <.button id="landing-refresh" type="button" phx-click="refresh" disabled={@refreshing}>
                <.icon
                  name="refresh-cw"
                  class={["size-4", @refreshing && "motion-safe:animate-spin"]}
                />
                {if @refreshing, do: "Обновление…", else: "Обновить из Яндекса"}
              </.button>
            </div>
            <p :if={@settings.sync_error} class="bs-alert bs-danger text-sm" role="alert">
              {@settings.sync_error}
            </p>
            <p :if={@settings.sync_at} class="bs-infra-muted text-sm">
              Последнее успешное обновление {local_time(@settings.sync_at)}.
            </p>
            <p :if={!@settings.sync_at && !@settings.sync_error} class="bs-infra-muted text-sm">
              Данные ещё не загружены.
            </p>
            <dl class="bs-infra-facts">
              <div>
                <dt>Визиты за 7 дней</dt><dd>{@settings.metrika_visits || "Нет данных"}</dd>
              </div>
              <div>
                <dt>Расход за 7 дней</dt><dd>{spend(@settings.direct_spend_micros)}</dd>
              </div>
              <div>
                <dt>Цена заявки из Директа</dt><dd>
                  {cost_per_lead(@settings.direct_spend_micros, @settings.sync_paid_leads)}
                </dd>
              </div>
              <div :if={@settings.direct_clicks}>
                <dt>Клики Директа</dt><dd>{@settings.direct_clicks}</dd>
              </div>
            </dl>
            <p :if={@settings.sync_from && @settings.sync_to} class="bs-infra-muted text-xs">
              Данные за {@settings.sync_from} – {@settings.sync_to} по Москве. Расход без НДС. Валюта кабинета · {@settings.direct_currency ||
                "не указана"}.
            </p>
            <p :if={@settings.direct_campaign_ids != []} class="bs-infra-muted text-xs">
              Для расчёта цены заявки используйте utm_source=yandex, utm_medium=cpc и utm_campaign=ID кампании.
            </p>
          </section>
        </section>

        <section :if={@tab == "settings"} id="landing-settings" class="max-w-3xl">
          <.form
            id="landing-settings-form"
            for={@form}
            phx-hook="LandingSettings"
            phx-change="edit_settings"
            phx-submit="save"
            class="bs-infra-page"
          >
            <fieldset
              class="bs-infra-card bs-infra-section space-y-3"
              aria-labelledby="landing-general"
            >
              <h2 id="landing-general" class="font-semibold">Лендинг и аналитика</h2>
              <.input field={@form[:canonical_url]} label="Адрес лендинга" />
              <.input
                field={@form[:tracking_enabled]}
                type="checkbox"
                label="Собственная аналитика"
              />
            </fieldset>

            <fieldset
              class="bs-infra-card bs-infra-section space-y-3"
              aria-labelledby="landing-metrika"
            >
              <h2 id="landing-metrika" class="font-semibold">Яндекс Метрика</h2>
              <.input
                field={@form[:metrika_enabled]}
                type="checkbox"
                label="Включить Яндекс Метрику"
              />
              <.input
                field={@form[:metrika_counter_id]}
                label="ID счётчика Метрики"
                inputmode="numeric"
              />
              <p class="bs-infra-muted text-sm">
                Цели JavaScript-событий в счётчике: lead_open, lead_success, contact_telegram, contact_vk, contact_phone.
              </p>
            </fieldset>

            <fieldset
              class="bs-infra-card bs-infra-section space-y-3"
              aria-labelledby="landing-direct"
            >
              <h2 id="landing-direct" class="font-semibold">Яндекс Директ</h2>
              <.input
                field={@form[:direct_currency]}
                label="Валюта кабинета Директа (например, RUB)"
                maxlength="3"
              />
              <.input field={@form[:direct_login]} label="Логин Директа" />
              <.input
                field={@form[:direct_campaign_ids]}
                value={@campaigns}
                label="ID кампаний через запятую"
              />
            </fieldset>

            <fieldset class="bs-infra-card bs-infra-section space-y-3" aria-labelledby="landing-token">
              <div class="bs-infra-toolbar">
                <h2 id="landing-token" class="font-semibold">Доступ к отчётам Яндекса</h2>
                <.status_badge
                  label={if @settings.yandex_token, do: "Токен подключён", else: "Токен не задан"}
                  tone={if @settings.yandex_token, do: :success, else: :muted}
                />
              </div>
              <p class="bs-infra-muted text-sm">
                Получите токен с доступом к Метрике и Директу в <a
                  class="bs-link underline"
                  href="https://oauth.yandex.ru/"
                  target="_blank"
                  rel="noopener noreferrer"
                >Яндекс OAuth</a>. Пустое поле сохраняет текущий токен. При переходе в другой раздел введите новый токен заново.
              </p>
              <.input
                id="settings_new_yandex_token"
                name="settings[new_yandex_token]"
                type="password"
                value=""
                label="Новый OAuth токен"
                autocomplete="new-password"
                maxlength="2000"
                errors={Enum.map(@form[:yandex_token].errors, &translate_error/1)}
              />
            </fieldset>

            <fieldset
              class="bs-infra-card bs-infra-section space-y-3"
              aria-labelledby="landing-telegram"
            >
              <h2 id="landing-telegram" class="font-semibold">Уведомления Telegram</h2>
              <.input
                field={@form[:telegram_chat_ids]}
                value={@chats}
                label="Telegram chat ID через запятую"
              />
            </fieldset>

            <div class="bs-infra-actions">
              <.button variant="primary" type="submit" phx-disable-with="Сохранение…">Сохранить настройки</.button>
            </div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end

  def period_links(assigns) do
    assigns =
      assign(
        assigns,
        :periods,
        if(assigns[:all], do: [{nil, "Всё время"} | @periods], else: @periods)
      )

    ~H"""
    <nav aria-label="Период статистики" class="flex flex-wrap gap-2">
      <.button
        :for={{period, label} <- @periods}
        patch={@path.(period)}
        aria-current={period == @period && "true"}
        variant={if period == @period, do: "primary", else: "outline"}
      >{label}</.button>
    </nav>
    """
  end

  defp metric(assigns) do
    assigns = assign_new(assigns, :to, fn -> nil end)

    ~H"""
    <div class="bs-infra-card bs-infra-section">
      <dt class="bs-infra-muted text-sm">{@label}</dt>
      <dd class="mt-1 text-lg font-semibold tabular-nums">
        <.link :if={@to} class="bs-link underline" navigate={@to}>{@value}</.link><span :if={!@to}>{@value}</span>
      </dd>
    </div>
    """
  end

  def landing_navigation(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <nav class="bs-page-tabs" aria-label="Разделы лендинга">
      <.link
        :for={{tab, label} <- @tabs}
        id={if @location == :sidebar, do: "landing-tab-#{tab}", else: "landing-header-tab-#{tab}"}
        patch={@tab != "links" && landing_path(tab, @period)}
        navigate={@tab == "links" && landing_path(tab, @period)}
        aria-current={@tab == tab && "page"}
      >{label}</.link>
      <.link navigate={landing_path("links", @period)} aria-current={@tab == "links" && "page"}>Ссылки</.link>
    </nav>
    """
  end
end
