defmodule BastionWeb.LeadLive do
  use BastionWeb, :live_view
  alias Bastion.Landing
  alias Bastion.Landing.{Leads, LeadNotification, Source}
  alias BastionWeb.Shared.Page
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @statuses [
    {"Новая", "new"},
    {"Связались", "contacted"},
    {"Подходит", "qualified"},
    {"Закрыта", "closed"}
  ]
  @delivery [
    {"Ожидает отправки", "pending"},
    {"Отправляется", "sending"},
    {"Доставлено", "delivered"},
    {"Не отправлено", "failed"},
    {"Требуется сверка с чатом", "unknown"},
    {"Отправка отменена", "cancelled"},
    {"Нет отправок", "none"}
  ]
  @intents [{"Расчёт подключения", "pricing"}, {"Демонстрация", "demo"}, {"Обращение", "other"}]
  @choices [
    {"period", "Период", [{"Сегодня (МСК)", "today"}, {"7 дней", "7"}, {"30 дней", "30"}]},
    {"status", "Статус", @statuses},
    {"intent", "Запрос", @intents},
    {"telegram", "Telegram", @delivery}
  ]
  @reasons %{
    "utm" => "Метки UTM",
    "direct" => "Нет достоверного сигнала",
    "franchise" => "Ссылка франшизы",
    "link" => "Код ссылки",
    "referrer" => "Внешний переход",
    "yclid" => "Рекламная метка Яндекса"
  }
  @fields [
    {"entry_path", "Страница входа"},
    {"referrer", "Реферер"},
    {"utm_source", "utm_source"},
    {"utm_medium", "utm_medium"},
    {"utm_campaign", "utm_campaign"},
    {"utm_content", "utm_content"},
    {"utm_term", "utm_term"},
    {"yclid", "Yandex Click ID"},
    {"dl_ref", "Код ссылки"}
  ]

  def legacy(p) do
    path = if valid_id?(p["lead"]), do: "/leads/" <> p["lead"], else: "/leads"

    lead_path(
      path,
      Map.merge(
        filters(p),
        Map.take(p, ~w(page size sort)) |> Map.filter(fn {_, v} -> is_binary(v) end)
      )
    )
  end

  defp valid_id?(v) when is_binary(v) and byte_size(v) <= 19,
    do: Regex.match?(~r/^[1-9][0-9]*$/, v) and String.to_integer(v) <= 9_223_372_036_854_775_807

  defp valid_id?(_), do: false

  defp filters(p) do
    choices =
      for {key, _, options} <- @choices,
          List.keymember?(options, p[key], 1),
          into: %{},
          do: {key, p[key]}

    fields =
      for key <- ~w(source campaign link_id visit),
          is_binary(p[key]),
          p[key] != "",
          key not in ["link_id", "visit"] or valid_id?(p[key]),
          into: %{},
          do: {key, p[key]}

    Map.merge(choices, fields)
  end

  defp lead_path(path, p) when map_size(p) == 0, do: path
  defp lead_path(path, p), do: path <> "?" <> URI.encode_query(p)

  @impl true
  def mount(_, _, socket),
    do:
      {:ok,
       assign(socket,
         search: "",
         choices: @choices,
         statuses: @statuses,
         fields: @fields,
         reasons: @reasons
       )}

  @impl true
  def handle_params(p, _, socket) do
    f = filters(p)
    page = Page.params(Map.delete(p, "q"))
    search = if p["search"] == "1", do: socket.assigns.search, else: ""
    base = if search == "", do: f, else: Map.put(f, "search", "1")

    params =
      Map.merge(
        base,
        Map.take(p, ~w(page size sort)) |> Map.filter(fn {_, v} -> is_binary(v) end)
      )

    socket =
      assign(socket,
        filters: f,
        search: search,
        base: lead_path("/leads", base),
        params: params,
        back: lead_path("/leads", params)
      )

    case socket.assigns.live_action do
      :index ->
        result = Page.query(Leads.query(f, search, page.sort), page)

        {:noreply,
         assign(socket,
           page_title: "Заявки",
           result: result,
           states: Leads.states(result.items),
           lead: nil
         )}

      :show ->
        {:noreply, load_card(socket, p["id"])}
    end
  end

  defp load_card(socket, id) do
    case Landing.get_lead(id) do
      nil ->
        assign(socket, lead: nil, page_title: "Заявка не найдена")

      l ->
        assign(socket,
          lead: l,
          page_title: l.name || "Заявка №#{l.id}",
          source: Source.read(l),
          raw: Source.clean(l.attribution),
          history: Leads.history(l.id),
          deliveries: LeadNotification.deliveries(l.id),
          form: to_form(%{"status" => l.status})
        )
    end
  end

  @impl true
  def handle_event("filter", p, socket) do
    search = String.trim(p["contact_search"] || "") |> String.slice(0, 200)
    f = filters(p)
    base = if search == "", do: f, else: Map.put(f, "search", "1")
    page = %{Page.params(Map.delete(p, "q")) | size: socket.assigns.result.size}

    {:noreply,
     push_patch(assign(socket, search: search),
       to: Page.path(lead_path("/leads", base), page, 1),
       replace: true
     )}
  end

  def handle_event("resize", p, socket),
    do:
      {:noreply,
       push_patch(socket,
         to: Page.change(socket.assigns.base, socket.assigns.result, "resize", p)
       )}

  def handle_event(
        "status",
        %{"status" => status},
        %{assigns: %{lead: %{id: id} = lead, live_action: :show}} = socket
      ) do
    result = Leads.change_status(lead, status, socket.assigns.current_admin)
    feedback(socket, id, result, "Статус заявки сохранён")
  end

  def handle_event(
        "retry",
        %{"id" => value},
        %{assigns: %{lead: %{id: id}, live_action: :show}} = socket
      ) do
    result = if valid_id?(value), do: LeadNotification.retry(id, String.to_integer(value))
    feedback(socket, id, result, "Повтор поставлен в очередь")
  end

  defp feedback(socket, id, result, message) do
    socket = load_card(socket, to_string(id))

    case result do
      {:ok, _} ->
        {:noreply, put_flash(socket, :info, message)}

      _ ->
        {:noreply, put_flash(socket, :error, "Действие недоступно. Проверьте актуальные данные.")}
    end
  end

  defp time(t), do: Calendar.strftime(DateTime.add(t, 10800), "%d.%m.%Y %H:%M:%S МСК")
  defp label(options, key), do: elem(List.keyfind(options, key, 1, {"Обращение", nil}), 0)
  defp status(key), do: label(@statuses, key)
  defp delivery(key), do: label(@delivery, key)
  defp intent(key), do: label(@intents, key)

  defp tone(key),
    do: %{"new" => :info, "qualified" => :success, "contacted" => :warning}[key] || :muted

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/leads"
    >
      <:back_link :if={@live_action == :show} patch={true} to={@back} label="Заявки" />
      <div :if={@live_action == :index} class="bs-infra-card">
        <.data_table
          id="leads"
          result={@result}
          base="/leads"
          private_search={@search}
          pagination_base={@base}
          chronological
          empty="Заявок не найдено"
        >
          <:filters>
            <.input
              :for={{key, title, options} <- @choices}
              type="select"
              name={key}
              label={title}
              options={[{"Все", ""} | options]}
              value={@filters[key] || ""}
            />
            <.input
              :for={
                {key, title} <- [
                  {"source", "Источник"},
                  {"campaign", "Кампания"},
                  {"link_id", "Номер ссылки"},
                  {"visit", "Номер визита"}
                ]
              }
              name={key}
              label={title}
              value={@filters[key] || ""}
              phx-debounce="400"
            />
          </:filters>
          <:heading>
            <th>Клиент и контакт</th><th>Дата</th><th>Запрос</th><th>Источник</th><th>
              Ссылка или кампания
            </th><th>Статус</th><th>Telegram</th>
          </:heading>
          <:row :let={items}>
            <tr :for={l <- items} id={"landing-lead-#{l.id}"} class="[overflow-wrap:anywhere]">
              <td>
                <.link
                  class="bs-link"
                  id={"lead-open-#{l.id}"}
                  patch={lead_path("/leads/#{l.id}", @params)}
                >{l.name ||
                  "Без имени"} · Открыть</.link><p>{l.contact}</p>
              </td>
              <td data-label="Дата">{time(l.inserted_at)}</td>
              <td data-label="Запрос">{intent(l.intent)}</td>
              <td data-label="Источник">{Source.label(l)}</td>
              <td data-label="Ссылка или кампания">
                {Source.read(l)["link_name"] || Source.read(l)["campaign"] || "—"}
              </td>
              <td data-label="Статус">
                <.status_badge label={status(l.status)} tone={tone(l.status)} />
              </td>
              <td data-label="Telegram">
                {Enum.map_join(@states[l.id] || ["none"], " · ", &delivery/1)}
              </td>
            </tr>
          </:row>
        </.data_table>
      </div>
      <p :if={@live_action == :show && !@lead} role="alert">Заявка не найдена</p>
      <div :if={@lead} class="bs-infra-page [overflow-wrap:anywhere]">
        <section class="bs-infra-card bs-infra-section space-y-3">
          <h2>Заявка №{@lead.id} · {status(@lead.status)}</h2>
          <p>{@lead.name || "Без имени"} · {@lead.contact}</p>
          <p>
            {intent(@lead.intent)}
            <span :if={@lead.intent not in [nil, "pricing", "demo"]}>{@lead.intent}</span>
          </p>
          <.form
            for={@form}
            id={"lead-status-#{@lead.id}"}
            phx-submit="status"
            class="flex flex-wrap gap-3 items-end"
          >
            <.input
              field={@form[:status]}
              type="select"
              label="Статус менеджера"
              options={@statuses}
            />
            <.button type="submit" variant="primary" phx-disable-with="Сохранение…">Сохранить</.button>
          </.form>
        </section>
        <section class="bs-infra-card bs-infra-section space-y-3">
          <h2>Атрибуция</h2>
          <p :if={@source["first_label"]}>Первый известный источник · {@source["first_label"]}</p>
          <p>
            {if @source["reason"] == "franchise", do: "Источник: ", else: "Источник заявки · "}{@source[
              "label"
            ]}
          </p>
          <p>{@reasons[@source["reason"]]} · правило {@source["version"]}</p>
          <p :if={@source["mismatch"]}>Метки расходятся с сохранённой ссылкой</p>
          <.link :if={@lead.link_id} navigate={"/landing/links/#{@lead.link_id}"} class="bs-link">{@source[
            "link_name"
          ]}</.link>
          <dl class="bs-infra-facts">
            <div :for={
              {key, title} <- [
                {"medium", "Канал"},
                {"campaign", "Кампания"},
                {"placement", "Размещение"}
              ]
            }>
              <dt>{title}</dt><dd>{@source[key] || "—"}</dd>
            </div>
            <div :for={{key, title} <- @fields}>
              <dt>{title}</dt><dd>{@raw[key] || "—"}</dd>
            </div>
          </dl>
        </section>
        <section class="bs-infra-card bs-infra-section space-y-3" id="lead-history">
          <h2>История</h2>
          <p>{time(@lead.inserted_at)} · Заявка получена</p>
          <p :for={c <- @history}>
            {time(c.inserted_at)} · {c.author} · {status(c.previous)} → {status(c.status)}
          </p>
        </section>
        <section class="bs-infra-card bs-infra-section space-y-3">
          <h2>Доставка Telegram</h2>
          <p :if={@deliveries == []}>
            {if @lead.telegram_recipients_captured,
              do: "Нет получателей",
              else: "Нет данных о доставке"}
          </p>
          <div :for={d <- @deliveries} id={"lead-delivery-#{d.id}"}>
            Чат {d.chat_id} · {delivery(d.state)}
            <span :if={d.attempted_at}> · {time(d.attempted_at)}</span>
            <span :if={d.telegram_message_id}> · сообщение №{d.telegram_message_id}</span>
            <.button
              :if={d.state == "failed"}
              phx-click="retry"
              phx-value-id={d.id}
              phx-disable-with="Повтор…"
            >Повторить</.button>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
