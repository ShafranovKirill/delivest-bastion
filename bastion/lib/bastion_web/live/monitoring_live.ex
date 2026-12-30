defmodule BastionWeb.MonitoringLive do
  use BastionWeb, :live_view
  import Ecto.Query
  alias Bastion.{Repo, Checks.Minute, Fleet, Nodes.Node, Instances.Instance}
  alias Bastion.Monitoring.{Incident, Delivery, Outbox}
  alias BastionWeb.{Measurement, Shared.Page}

  @monitor [
    {"Состояние", "/monitoring"},
    {"Инциденты", "/monitoring/incidents"},
    {"Проверки", "/monitoring/checks"}
  ]
  @settings [
    {"Хранилище", "/settings/s3"},
    {"Проверки", "/settings/monitoring"},
    {"Telegram", "/settings/notifications"}
  ]
  def tabs(assigns) do
    assigns =
      assign(
        assigns,
        :tabs,
        if(String.starts_with?(assigns.path, "/settings"), do: @settings, else: @monitor)
      )

    ~H"""
    <nav class="bs-page-tabs" aria-label="Разделы">
      <.link :for={{label, path} <- @tabs} navigate={path} aria-current={path == @path && "page"}>{label}</.link>
    </nav>
    """
  end

  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: :timer.send_interval(15000, :tick)
    {:ok, socket}
  end

  @impl true
  def handle_params(params, url, socket) do
    path = URI.parse(url).path
    state = if params["state"] in ~w(open closed missed cycles), do: params["state"]

    target =
      case Ecto.UUID.cast(params["target"]) do
        {:ok, id} -> id
        _ -> nil
      end

    filters = Map.reject(%{state: state, target: target}, fn {_, v} -> is_nil(v) end)
    base = if filters == %{}, do: path, else: path <> "?" <> URI.encode_query(filters)
    {title, _} = Enum.find(@settings ++ @monitor, fn {_, p} -> p == path end)

    {:noreply,
     assign(socket,
       path: path,
       base: base,
       title: title,
       state: state,
       target: target,
       page: Page.params(params)
     )
     |> load()}
  end

  @impl true
  def handle_info(:tick, socket) do
    if socket.assigns.live_action in [:checks, :incidents],
      do: {:noreply, socket},
      else: {:noreply, load(socket)}
  end

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"] do
    {:noreply,
     push_patch(socket,
       to: Page.change(socket.assigns.base, socket.assigns.page, event, params),
       replace: true
     )}
  end

  defp load(socket) do
    a = socket.assigns
    dir = if a.page.sort == "asc", do: :desc, else: :asc
    term = "%" <> String.slice(a.page.q, 0, 100) <> "%"

    result =
      case a.live_action do
        :incidents ->
          q =
            from i in Incident,
              where:
                ilike(fragment("?->>'name'", i.facts), ^term) or
                  ilike(fragment("(?->'sites')::text", i.facts), ^term),
              order_by: [{^dir, i.started_at}, {^dir, i.id}]

          q =
            case a.state do
              "open" -> from i in q, where: is_nil(i.ended_at)
              "closed" -> from i in q, where: not is_nil(i.ended_at)
              _ -> q
            end

          Page.query(q, a.page)

        :checks when a.state == "cycles" ->
          Page.query(
            from(c in "check_cycles",
              where: c.state == "missed",
              order_by: [{^dir, c.minute}],
              select: type(c.minute, :utc_datetime)
            ),
            a.page
          )

        :checks ->
          q =
            from m in Minute,
              left_join: n in Node,
              on: m.kind == "node" and n.id == m.target_id,
              left_join: i in Instance,
              on: m.kind == "instance" and i.id == m.target_id,
              order_by: [{^dir, m.minute}, {^dir, m.id}],
              select: {m, coalesce(n.name, i.name)}

          q =
            if a.page.q == "",
              do: q,
              else: from([m, n, i] in q, where: ilike(n.name, ^term) or ilike(i.name, ^term))

          q = if a.target, do: from(m in q, where: m.target_id == ^a.target), else: q

          q =
            if a.state == "missed",
              do: from(m in q, where: m.state in ["missed", "worker_error"]),
              else: q

          Page.query(q, a.page)

        _ ->
          nil
      end

    assign(socket,
      result: result,
      now: DateTime.utc_now(),
      problem: Outbox.problem(),
      chats: Outbox.chats(),
      deliveries: Repo.all(from d in Delivery, group_by: d.status, select: {d.status, count()})
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@title}
      current_path={
        if @live_action in [:notifications, :settings], do: "/settings/s3", else: "/monitoring"
      }
      group_title={
        if @live_action in [:notifications, :settings], do: "Настройки", else: "Мониторинг"
      }
    >
      <:navigation><.tabs path={@path} /></:navigation>
      <div class="bs-infra-page">
        <p :if={@problem} role="alert" class="text-error">Оповещения не работают · {@problem}</p>
        <Measurement.summary :if={@live_action in [:monitor, :settings]} now={@now} />
        <section :if={@live_action in [:monitor, :settings]} class="bs-infra-card bs-infra-section">
          <h2>Планировщик Oban</h2>
          <p>Каждую минуту · тайм-аут 10 с · свежесть heartbeat 90 с · журнал 30 дней</p>
          <p>
            Независимые очереди public_checks и node_checks. Витрина и API проверяются параллельно.
          </p>
          <.link class="bs-link" navigate="/monitoring/checks?state=missed">Пропуски и ошибки проверки</.link>
        </section>
        <section :if={@live_action == :notifications} class="bs-infra-card bs-infra-section">
          <h2>Telegram · инциденты</h2>
          <p>Получатели из TELEGRAM_CHAT_ID и INCIDENT_CHAT_IDS</p>
          <p :for={chat <- @chats}>Чат {chat}</p>
          <p :for={{state, n} <- @deliveries}>{BastionWeb.IncidentLive.status(state)} · {n}</p>
          <.link navigate="/monitoring/incidents" class="bs-link">Доставка и повтор в карточке инцидента</.link>
        </section>
        <section :if={@result} class="bs-infra-card bs-infra-section">
          <nav
            :if={@live_action == :incidents}
            class="bs-page-tabs"
            aria-label="Состояние инцидента"
          >
            <.link
              :for={{s, label} <- [{nil, "Все"}, {"open", "Открытые"}, {"closed", "Завершённые"}]}
              patch={if s, do: @path <> "?state=" <> s, else: @path}
              aria-current={@state == s && "page"}
            >{label}</.link>
          </nav>
          <div :if={@live_action == :checks}>
            <.link
              class="bs-link"
              patch={if @state == "missed" || @target, do: @path, else: @path <> "?state=missed"}
            >{if @state == "missed" || @target, do: "Все проверки", else: "Пропуски и ошибки"}</.link>
            <.link :if={@state != "cycles"} class="bs-link" patch="/monitoring/checks?state=cycles">Пропущенные циклы</.link>
            <div :if={@state == "cycles"}>
              <.link class="bs-link" patch="/monitoring/checks">Все проверки</.link>
              <p :for={at <- @result.items}>Пропущен цикл · {Fleet.time(at)}</p>
              <p :if={@result.total == 0}>Пропущенных циклов нет</p>
              <.pagination id="cycles" result={@result} base={@base} />
            </div>
          </div>
          <.data_table
            :if={@live_action != :checks || @state != "cycles"}
            id="monitor-list"
            chronological
            base={@base}
            result={@result}
            empty="Нет записей"
          >
            <:heading>
              <th>Время</th><th>Объект</th><th>Состояние</th>
            </:heading>
            <:row :let={items}>
              <%= if @live_action == :incidents do %>
                <tr :for={i <- items}>
                  <td>{Fleet.time(i.started_at)}</td>
                  <td>
                    <.link
                      class="bs-link"
                      navigate={
                        ~p"/monitoring/incidents/#{i.id}?#{%{from: Page.path(@base, @result, @result.page)}}"
                      }
                    >{i.facts["name"]} · №{i.id}</.link>
                  </td>
                  <td>
                    {if i.ended_at, do: "Завершён", else: "Открыт"} · {i.facts["reason"] ||
                      i.facts["management"] || "Доступность сервисов"}
                  </td>
                </tr>
              <% else %>
                <tr :for={{m, name} <- items}>
                  <td>
                    {Fleet.time(m.minute)} <span :if={m.duration_ms}>· {m.duration_ms} мс</span>
                  </td>
                  <td>
                    <.link
                      :if={name}
                      class="bs-link"
                      navigate={
                        if m.kind == "node",
                          do: ~p"/nodes/#{m.target_id}",
                          else: ~p"/instances/#{m.target_id}/state"
                      }
                    >{name}</.link>{if !name, do: "Объект удалён"}
                  </td>
                  <td>{Measurement.describe(m)}</td>
                </tr>
              <% end %>
            </:row>
          </.data_table>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
