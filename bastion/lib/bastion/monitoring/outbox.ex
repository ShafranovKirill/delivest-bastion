defmodule Bastion.Monitoring.Outbox do
  use Oban.Worker, queue: :incident_delivery, max_attempts: 20
  import Ecto.Query
  alias Bastion.{Alerts, Repo, Telegram}
  alias Bastion.Monitoring.{Delivery, Event, Incident}

  def chats do
    [Telegram.chat_id() | Application.get_env(:bastion, :incident_chats, [])]
    |> Enum.map(&String.trim(to_string(&1)))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def problem do
    cond do
      Application.get_env(:bastion, :fleet, [])[:notify] != true ->
        "отключён флаг MANAGED_FLEET_ALERTS_ENABLED"

      String.trim(to_string(Telegram.token())) == "" ->
        "не настроен бот"

      chats() == [] ->
        "нет чата"

      true ->
        nil
    end
  end

  def enqueue(event, delay) do
    for chat <- chats() do
      row =
        Repo.insert!(%Delivery{
          recipient: chat,
          event_id: event.id,
          status: "pending",
          next_at: DateTime.add(event.at, delay)
        })

      schedule(row)
    end
  end

  defp schedule(row), do: Oban.insert!(new(%{id: row.id}, scheduled_at: row.next_at))

  # Recover an interrupted send even when the original job stayed executing.
  def recover(now) do
    Repo.transaction(fn ->
      {_, rows} =
        Repo.update_all(
          from(d in Delivery, where: d.status == "sending" and d.next_at <= ^now, select: d),
          set: [status: "retry", error: "Отправка прервана"]
        )

      Enum.each(rows, &schedule/1)
      # A process can die before claiming the delivery. Cover orphaned jobs too.
      cutoff = DateTime.add(now, -60)

      overdue =
        Repo.all(
          from d in Delivery,
            as: :delivery,
            where: d.status in ["pending", "retry"] and d.next_at < ^cutoff,
            where:
              not exists(
                from j in Oban.Job,
                  where:
                    j.queue == "incident_delivery" and
                      j.state in ["scheduled", "available", "retryable"] and
                      fragment("?->>'id' = ?::text", j.args, parent_as(:delivery).id)
              )
        )

      Enum.each(overdue, &schedule/1)
    end)
  end

  def retry(id, incident_id) do
    Repo.transaction(fn ->
      row =
        Repo.one(
          from d in Delivery,
            join: e in Event,
            on: e.id == d.event_id,
            where: d.id == ^id and e.incident_id == ^incident_id and d.status == "failed",
            select: d,
            lock: "FOR UPDATE"
        )

      if row && row.recipient in chats() && is_nil(problem()) do
        row
        |> Ecto.Changeset.change(status: "pending", next_at: DateTime.utc_now())
        |> Repo.update!()
        |> schedule()
      else
        Repo.rollback(:not_allowed)
      end
    end)
  end

  @impl true
  def perform(%{args: %{"id" => id}}), do: run(id, DateTime.utc_now())

  def run(id, now, send_fun \\ &Alerts.deliver_incident/3) do
    {:ok, claim} = Repo.transaction(fn -> claim(id, now) end)

    case claim do
      {%Delivery{} = row, event, original} ->
        started = System.monotonic_time(:second)

        result =
          try do
            send_fun.(row.recipient, event.text, original)
          rescue
            _ -> :unknown
          end

        finish(row, DateTime.add(now, System.monotonic_time(:second) - started), result)

      other ->
        other
    end
  end

  defp claim(id, now) do
    preview = Repo.get!(Delivery, id)
    event = Repo.one!(from e in Event, where: e.id == ^preview.event_id, lock: "FOR UPDATE")
    row = Repo.one!(from d in Delivery, where: d.id == ^id, lock: "FOR UPDATE")
    scope = Repo.get!(Incident, event.incident_id).scope

    earlier =
      from d in Delivery,
        join: e in Event,
        on: e.id == d.event_id,
        join: i in Incident,
        on: e.incident_id == i.id,
        where: i.scope == ^scope and d.recipient == ^row.recipient and e.id < ^event.id

    cond do
      row.status in ["sent", "failed"] ->
        :ok

      DateTime.after?(row.next_at, now) ->
        {:snooze, max(1, DateTime.diff(row.next_at, now))}

      problem() != nil or row.recipient not in chats() ->
        save_delivery(row, status: "failed", error: problem() || "чат исключён")
        :ok

      Repo.exists?(from d in earlier, where: d.status != "sent") ->
        {:snooze, 10}

      true ->
        original =
          Repo.one(
            from [d, e] in earlier,
              where: e.incident_id == ^event.incident_id and e.version == 1,
              select: d.message_id
          )

        lease =
          save_delivery(row,
            status: "sending",
            attempts: row.attempts + 1,
            first_attempt_at: row.first_attempt_at || now,
            next_at: DateTime.add(now, 60)
          )

        {lease, event, original}
    end
  end

  defp save_delivery(row, attrs), do: row |> Ecto.Changeset.change(attrs) |> Repo.update!()

  defp finish(row, now, result) do
    delay = min(3600, Integer.pow(2, min(12, row.attempts)))

    attrs =
      case result do
        {:ok, id} when is_integer(id) ->
          [status: "sent", message_id: id, error: nil, next_at: nil]

        {:error, {:telegram_rejected, code}} when code in [400, 401, 403, 404] ->
          [status: "failed", error: "HTTP #{code}", next_at: nil]

        {:error, {:rate_limit, seconds}} ->
          [status: "retry", error: "HTTP 429", next_at: DateTime.add(now, max(seconds, delay))]

        _ ->
          [
            status: "retry",
            error: "Нет подтверждения Telegram",
            next_at: DateTime.add(now, delay)
          ]
      end

    Repo.transaction(fn ->
      {n, _} =
        Repo.update_all(
          from(d in Delivery,
            where: d.id == ^row.id and d.status == "sending" and d.attempts == ^row.attempts
          ),
          set: attrs
        )

      if n == 1 and attrs[:status] == "retry", do: schedule(Repo.get!(Delivery, row.id))
    end)

    :ok
  end
end
