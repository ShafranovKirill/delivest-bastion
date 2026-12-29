defmodule BastionWeb.IncidentLive do
  use BastionWeb, :live_view
  import Ecto.Query
  alias BastionWeb.Shared.Page
  alias Bastion.Repo
  alias Bastion.Monitoring.{Incident, Event, Delivery, Outbox}
  @impl true
  def mount(%{"id" => id}, _, socket) do
    with {n, ""} when n > 0 and n < 9_223_372_036_854_775_808 <- Integer.parse(id),
         %Incident{} = incident <- Repo.get(Incident, n) do
      if connected?(socket), do: :timer.send_interval(15000, :refresh)
      {:ok, assign(socket, incident: incident)}
    else
      _ -> {:ok, redirect(socket, to: ~p"/")}
    end
  end

  @impl true
  def handle_params(params, _, socket) do
    back =
      case params["from"] do
        "/monitoring/incidents?" <> query ->
          "/monitoring/incidents?" <>
            URI.encode_query(Map.take(URI.decode_query(query), ~w(state page size sort q)))

        _ ->
          "/monitoring/incidents"
      end

    base = ~p"/monitoring/incidents/#{socket.assigns.incident.id}?#{%{from: back}}"

    {:noreply,
     load(
       assign(socket, back: back, base: base, page: Page.params(params)),
       socket.assigns.incident
     )}
  end

  @impl true
  def handle_info(:refresh, socket),
    do: {:noreply, load(socket, Repo.reload!(socket.assigns.incident))}

  defp load(socket, incident) do
    result =
      Page.query(
        from(e in Event, where: e.incident_id == ^incident.id, order_by: [desc: e.version]),
        socket.assigns.page
      )

    events = result.items
    ids = Enum.map(events, & &1.id)
    rows = Repo.all(from d in Delivery, where: d.event_id in ^ids, order_by: d.id)

    socket
    |> assign(
      result: result,
      incident: incident,
      rows: Enum.group_by(rows, & &1.event_id),
      problem: Outbox.problem()
    )
    |> stream(:events, events, reset: true)
  end

  @impl true
  def handle_event("resize", params, socket) do
    {:noreply,
     push_patch(socket,
       to: Page.change(socket.assigns.base, socket.assigns.page, "resize", params)
     )}
  end

  def handle_event("retry", %{"id" => id}, socket) do
    incident = socket.assigns.incident

    with {n, ""} when n > 0 and n < 9_223_372_036_854_775_808 <- Integer.parse(id),
         {:ok, _} <- Outbox.retry(n, incident.id) do
      {:noreply, load(socket, incident)}
    else
      _ -> {:noreply, put_flash(socket, :error, "Повтор недоступен")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={"Инцидент №#{@incident.id}"}
      current_path="/monitoring/incidents"
    >
      <:back_link to={@back} label="Инциденты" />
      <.link
        :if={@incident.facts["node"]}
        navigate={~p"/nodes/#{@incident.facts["node"]}"}
        class="bs-link"
      >Карточка ноды</.link>
      <p :if={@problem} role="alert" class="text-error">Оповещения не работают · {@problem}</p>
      <div id="incident-events" phx-update="stream">
        <section :for={{id, e} <- @streams.events} id={id} class="overview-panel">
          <h2>{Bastion.Fleet.time(e.at)} · версия {e.version}</h2>
          <p class="whitespace-pre-line break-words">{e.text}</p>
          <.link
            :for={{key, site} <- e.facts["sites"] || %{}}
            class="bs-link block"
            navigate={~p"/instances/#{key}/state"}
          >{site["name"]} · {site["state"]}</.link>
          <div :for={{row, index} <- Enum.with_index(@rows[e.id] || [], 1)} id={"delivery-#{row.id}"}>
            Получатель {index} · {status(row.status)} · первая попытка {Bastion.Fleet.time(
              row.first_attempt_at
            )} {row.error}
            <.button
              :if={row.status == "failed" and is_nil(@problem) and row.recipient in Outbox.chats()}
              type="button"
              phx-click="retry"
              phx-value-id={row.id}
            >Повторить</.button>
          </div>
        </section>
      </div>
      <.pagination id="events" result={@result} base={@base} />
    </Layouts.app>
    """
  end

  def status(s),
    do:
      %{
        "pending" => "В очереди",
        "sending" => "Отправка",
        "sent" => "Доставлено",
        "retry" => "Ожидает повтора",
        "failed" => "Ошибка"
      }[s]
end
