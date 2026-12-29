defmodule BastionWeb.IncidentLive do
  use BastionWeb, :live_view
  import Ecto.Query
  alias Bastion.Repo
  alias Bastion.Monitoring.{Incident, Event, Delivery, Outbox}
  @impl true
  def mount(%{"id" => id}, _, socket) do
    with {n, ""} when n > 0 and n < 9_223_372_036_854_775_808 <- Integer.parse(id),
         %Incident{} = incident <- Repo.get(Incident, n) do
      {:ok, load(socket, incident)}
    else
      _ -> {:ok, redirect(socket, to: ~p"/")}
    end
  end

  defp load(socket, incident) do
    events =
      Repo.all(from e in Event, where: e.incident_id == ^incident.id, order_by: [desc: e.version])

    rows =
      Repo.all(
        from d in Delivery,
          join: e in Event,
          on: d.event_id == e.id,
          where: e.incident_id == ^incident.id,
          order_by: d.id
      )

    socket
    |> assign(
      incident: incident,
      rows: Enum.group_by(rows, & &1.event_id),
      problem: Outbox.problem()
    )
    |> stream(:events, events, reset: true)
  end

  @impl true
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
      <p :if={@problem} role="alert" class="text-error">Оповещения не работают · {@problem}</p>
      <div id="incident-events" phx-update="stream">
        <section :for={{id, e} <- @streams.events} id={id} class="overview-panel">
          <h2>{Bastion.Fleet.time(e.at)} · версия {e.version}</h2>
          <p class="whitespace-pre-line break-words">{e.text}</p>
          <p :for={{_, site} <- e.facts["sites"] || %{}}>{site["name"]} · {site["state"]}</p>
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
    </Layouts.app>
    """
  end

  defp status(s),
    do:
      %{
        "pending" => "В очереди",
        "sending" => "Отправка",
        "sent" => "Доставлено",
        "retry" => "Ожидает повтора",
        "failed" => "Ошибка"
      }[s]
end
