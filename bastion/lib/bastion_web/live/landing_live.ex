defmodule BastionWeb.LandingLive do
  use BastionWeb, :live_view

  alias Bastion.Landing
  alias Bastion.Landing.{LeadNotification, Settings, Yandex}

  import BastionWeb.Shared.InfrastructureComponents,
    only: [infrastructure_dialog: 1, infrastructure_feedback: 1]

  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @tabs [{"overview", "Обзор"}, {"leads", "Заявки"}, {"settings", "Настройки"}]
  @periods [{"today", "Сегодня"}, {"7", "7 дней"}, {"30", "30 дней"}]
  @statuses ~w(new contacted qualified closed)
  @attribution [
    {"utm_source", "Источник"},
    {"utm_medium", "Канал"},
    {"utm_campaign", "Кампания"},
    {"utm_content", "Содержание"},
    {"utm_term", "Ключевое слово"},
    {"yclid", "Yandex Click ID"},
    {"referrer", "Реферер"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(30_000, :refresh_landing)

    {:ok,
     assign(socket,
       page_title: "Лендинг",
       tabs: @tabs,
       periods: @periods,
       attribution_fields: @attribution,
       statuses: Enum.map(@statuses, &{status_label(&1), &1}),
       refreshing: false,
       form: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in ~w(leads settings), do: params["tab"], else: "overview"
    period = if params["period"] in ~w(today 7 30), do: params["period"], else: "7"

    {:noreply,
     socket
     |> assign(tab: tab, period: period, lead_id: params["lead"], lead_feedback: nil)
     |> load()}
  end

  @impl true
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

  def handle_event("close_lead", _, socket) do
    {:noreply,
     push_patch(socket, to: landing_path("leads", socket.assigns.period), replace: true)}
  end

  def handle_event("status", %{"status" => status}, socket) do
    result =
      case socket.assigns.lead do
        %{id: id} -> Landing.update_lead_status(id, status)
        nil -> {:error, :not_found}
      end

    {kind, message} =
      case result do
        {:ok, _} -> {:info, "Статус заявки обновлён"}
        _ -> {:error, "Не удалось изменить статус"}
      end

    {:noreply, socket |> assign(lead_feedback: {kind, message}) |> load()}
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
    do: {:noreply, if(socket.assigns.tab in ~w(overview leads), do: load(socket), else: socket)}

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

  defp load(%{assigns: %{tab: "leads", lead_id: lead_id, period: period}} = socket) do
    lead = Landing.get_lead(lead_id)

    assign(socket,
      leads: Landing.list_leads(period),
      lead: lead,
      deliveries: if(lead, do: LeadNotification.deliveries(lead.id), else: [])
    )
  end

  defp load(%{assigns: %{period: period}} = socket) do
    settings = Landing.settings()

    attributed_leads =
      if settings.sync_from && settings.sync_to do
        Landing.attributed_lead_count(
          settings.sync_from,
          settings.sync_to,
          settings.direct_campaign_ids
        )
      end

    assign(socket,
      settings: settings,
      summary: Landing.summary(period),
      attributed_leads: attributed_leads
    )
  end

  defp delivery_label("pending"), do: "Ожидает отправки"
  defp delivery_label("sending"), do: "Отправляется"
  defp delivery_label("delivered"), do: "Доставлено"
  defp delivery_label("failed"), do: "Не отправлено"
  defp delivery_label("unknown"), do: "Требуется сверка с чатом"
  defp delivery_label("cancelled"), do: "Отправка отменена"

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

  defp landing_path(tab, period, lead_id \\ nil) do
    params = if tab == "overview", do: %{}, else: %{tab: tab}
    params = if period == "7", do: params, else: Map.put(params, :period, period)
    params = if lead_id, do: Map.put(params, :lead, lead_id), else: params
    ~p"/landing?#{params}"
  end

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

  defp status_label("new"), do: "Новая"
  defp status_label("contacted"), do: "Связались"
  defp status_label("qualified"), do: "Подходит"
  defp status_label("closed"), do: "Закрыта"

  defp intent_label("pricing"), do: "Расчёт подключения"
  defp intent_label("demo"), do: "Демонстрация"
  defp intent_label(_), do: "Обращение"

  defp status_tone("new"), do: :info
  defp status_tone("contacted"), do: :warning
  defp status_tone("qualified"), do: :success
  defp status_tone(_), do: :muted

  defp local_time(time),
    do: Calendar.strftime(DateTime.add(time, 3 * 3600), "%d.%m.%Y %H:%M") <> " МСК"

  defp conversion(%{sessions: 0}), do: "Нет данных"
  defp conversion(s), do: decimal(100 * s.converted_sessions / s.sessions) <> " %"
  defp decimal(value), do: :erlang.float_to_binary(value, decimals: 1)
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
        <nav class="bs-page-tabs" aria-label="Разделы лендинга">
          <.link
            :for={{tab, label} <- @tabs}
            id={if location == :sidebar, do: "landing-tab-#{tab}", else: "landing-header-tab-#{tab}"}
            patch={landing_path(tab, @period)}
            aria-current={@tab == tab && "page"}
          >{label}</.link>
        </nav>
      </:navigation>
      <div class="bs-infra-page">
        <section :if={@tab == "overview"} id="landing-overview" class="bs-infra-page">
          <.period_links tab={@tab} period={@period} periods={@periods} />

          <dl class="bs-landing-metrics">
            <.metric label="Просмотры" value={@summary.views} />
            <.metric label="Визиты" value={@summary.sessions} />
            <.metric label="Заявки" value={@summary.leads} />
            <.metric label="Конверсия в заявку" value={conversion(@summary)} />
          </dl>

          <section class="bs-infra-card bs-infra-section space-y-2">
            <h2 class="font-semibold">Источники просмотров</h2>
            <p :if={@summary.sources == []} class="bs-infra-muted text-sm">
              За выбранный период просмотров нет.
            </p>
            <dl :if={@summary.sources != []} class="bs-infra-facts">
              <div :for={{source, count} <- @summary.sources}>
                <dt>{if source == "direct", do: "Прямой", else: source}</dt>
                <dd>{count}</dd>
              </div>
            </dl>
            <p class="bs-infra-muted text-xs">Новый визит после 30 минут бездействия.</p>
          </section>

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
                  {cost_per_lead(@settings.direct_spend_micros, @attributed_leads)}
                </dd>
              </div>
              <div :if={@settings.direct_clicks}>
                <dt>Клики Директа</dt><dd>{@settings.direct_clicks}</dd>
              </div>
            </dl>
            <p :if={@settings.sync_from && @settings.sync_to} class="bs-infra-muted text-xs">
              Данные за {@settings.sync_from} – {@settings.sync_to} по Москве. Расход в валюте кабинета без НДС.
            </p>
            <p :if={@settings.direct_campaign_ids != []} class="bs-infra-muted text-xs">
              Для расчёта цены заявки используйте utm_source=yandex, utm_medium=cpc и utm_campaign=ID кампании.
            </p>
          </section>
        </section>

        <section :if={@tab == "leads"} id="landing-leads" class="bs-infra-page">
          <.period_links tab={@tab} period={@period} periods={@periods} />

          <div class="bs-infra-card">
            <p :if={@leads == []} class="bs-infra-section bs-infra-muted" role="status">
              За выбранный период заявок нет.
            </p>
            <table
              :if={@leads != []}
              class="bs-infra-table bs-record-table"
              data-slot="table"
              aria-label="Заявки лендинга"
            >
              <thead>
                <tr>
                  <th scope="col">Заявитель</th>
                  <th scope="col">Статус</th>
                  <th scope="col">Дата</th>
                  <th scope="col">Запрос</th>
                  <th scope="col">Источник</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={lead <- @leads} id={"landing-lead-#{lead.id}"}>
                  <td>
                    <.link
                      id={"lead-open-#{lead.id}"}
                      patch={landing_path(@tab, @period, lead.id)}
                      class="bs-link font-medium hover:underline"
                    >
                      {lead.name || "Без имени"}
                    </.link>
                  </td>
                  <td class="bs-record-status">
                    <.status_badge label={status_label(lead.status)} tone={status_tone(lead.status)} />
                  </td>
                  <td data-label="Дата">{local_time(lead.inserted_at)}</td>
                  <td data-label="Запрос">{intent_label(lead.intent)}</td>
                  <td data-label="Источник">{source_label(lead.attribution)}</td>
                </tr>
              </tbody>
            </table>
          </div>

          <.infrastructure_dialog
            :if={@lead_id}
            id={"landing-lead-sheet-#{@lead_id}"}
            title={if @lead, do: @lead.name || "Заявка", else: "Заявка недоступна"}
            return_focus={if @lead, do: "lead-open-#{@lead.id}", else: "landing-tab-leads"}
            variant="sheet"
            close_event="close_lead"
          >
            <div :if={@lead} class="bs-sheet-section">
              <dl class="bs-infra-facts">
                <div>
                  <dt>Контакт</dt><dd class="break-all">{@lead.contact}</dd>
                </div>
                <div>
                  <dt>Дата</dt><dd>{local_time(@lead.inserted_at)}</dd>
                </div>
                <div class="col-span-full">
                  <dt>Запрос</dt><dd class="break-words">{intent_label(@lead.intent)}</dd>
                  <dd :if={@lead.intent && @lead.intent not in ~w(pricing demo)} class="break-words">
                    {@lead.intent}
                  </dd>
                </div>
                <div :if={@lead.telegram_recipients_captured} class="col-span-full">
                  <dt>Уведомления Telegram</dt>
                  <dd :if={@deliveries == []}>Получатели не настроены</dd>
                  <dd :for={delivery <- @deliveries} id={"lead-delivery-#{delivery.id}"}>
                    Чат {delivery.chat_id} · {delivery_label(delivery.state)}
                    <span :if={delivery.telegram_message_id}>
                      (сообщение №{delivery.telegram_message_id})
                    </span>
                  </dd>
                </div>
              </dl>
              <.form
                id={"lead-status-#{@lead.id}"}
                for={%{}}
                phx-submit="status"
                class="bs-infra-form"
              >
                <.input
                  id={"lead-status-choice-#{@lead.id}"}
                  type="select"
                  name="status"
                  label="Статус"
                  options={@statuses}
                  value={@lead.status}
                />
                <.button variant="primary" type="submit" phx-disable-with="Сохранение…">Сохранить статус</.button>
              </.form>
              <.infrastructure_feedback feedback={@lead_feedback} />
              <h3 class="font-semibold text-sm">Атрибуция</h3>
              <p :if={franchise_source(@lead.attribution)} class="bs-infra-muted text-sm">
                Источник: {franchise_source(@lead.attribution)}
              </p>
              <p :if={map_size(@lead.attribution) == 0} class="bs-infra-muted text-sm">
                Прямой переход.
              </p>
              <dl class="bs-infra-facts">
                <div
                  :for={{key, label} <- @attribution_fields}
                  :if={@lead.attribution[key] not in [nil, ""]}
                >
                  <dt>{label}</dt><dd class="break-all">{@lead.attribution[key]}</dd>
                </div>
              </dl>
            </div>
            <p :if={!@lead} class="bs-infra-muted text-sm">Заявка не найдена за выбранный период.</p>
          </.infrastructure_dialog>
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

  defp period_links(assigns) do
    ~H"""
    <nav aria-label="Период статистики" class="flex flex-wrap gap-2">
      <.link
        :for={{period, label} <- @periods}
        patch={landing_path(@tab, period)}
        aria-current={period == @period && "true"}
        class={[
          "bs-button",
          if(period == @period, do: "bs-button-primary", else: "bs-button-outline")
        ]}
      >{label}</.link>
    </nav>
    """
  end

  defp metric(assigns) do
    ~H"""
    <div class="bs-infra-card bs-infra-section">
      <dt class="bs-infra-muted text-sm">{@label}</dt>
      <dd class="mt-1 text-lg font-semibold tabular-nums">{@value}</dd>
    </div>
    """
  end

  defp source_label(attribution),
    do: franchise_source(attribution) || attribution["utm_source"] || "Прямой"

  defp franchise_source(%{
         "utm_medium" => "referral",
         "utm_campaign" => name,
         "utm_content" => placement,
         "utm_source" => site
       })
       when is_binary(name) and name != "" and is_binary(site) and site != "" do
    case placement do
      "delivest_sidebar" -> franchise_source_label(name, site, "Сайдбар")
      "delivest_footer" -> franchise_source_label(name, site, "Подвал сайта")
      _ -> nil
    end
  end

  defp franchise_source(_), do: nil

  defp franchise_source_label(name, site, placement) do
    if name == site, do: "#{site} · #{placement}", else: "#{name} · #{site} · #{placement}"
  end
end
