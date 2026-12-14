defmodule Bastion.PaymentReminderWorker do
  use Oban.Worker, queue: :checks, max_attempts: 1
  import Ecto.Query
  alias Bastion.{PaymentReminder, Repo, Telegram, TelegramDelivery}
  alias Bastion.Instances.Instance
  alias Bastion.Landing.LeadDelivery

  # Moscow is UTC+3; no external timezone database is required.
  def today, do: DateTime.utc_now() |> moscow_time() |> DateTime.to_date()

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()
    TelegramDelivery.review_stale(PaymentReminder, now)
    TelegramDelivery.review_stale(LeadDelivery, now)
    deliver_due_at(&DateTime.utc_now/0)
  end

  def deliver_due(now), do: deliver_due_at(fn -> now end)

  defp deliver_due_at(clock) do
    local = moscow_time(clock.())

    cond do
      Repo.in_transaction?() -> {:error, :transaction_open}
      local.hour >= 9 and Telegram.configured?() -> deliver_on(DateTime.to_date(local), clock)
      true -> :ok
    end
  end

  defp deliver_on(due_on, clock) do
    results =
      Repo.all(from i in Instance, where: i.payment_due_on == ^due_on, select: i.id)
      |> Enum.map(&deliver(&1, due_on, clock))

    Enum.find(results, :ok, &match?({:error, _}, &1))
  end

  defp deliver(id, due_on, clock) do
    with {:ok, %PaymentReminder{} = reminder} <- reserve(id, due_on) do
      TelegramDelivery.deliver(reminder, fn -> prepare_request(id, due_on, clock) end)
    else
      {:ok, nil} -> :ok
      error -> error
    end
  end

  defp reserve(id, due_on) do
    Repo.transaction(fn ->
      instance =
        Repo.one(
          from i in Instance,
            where: i.id == ^id and i.payment_due_on == ^due_on,
            lock: "FOR UPDATE",
            select: i.id
        )

      if instance do
        case Repo.insert(%PaymentReminder{instance_id: id, due_on: due_on},
               on_conflict: :nothing,
               conflict_target: [:instance_id, :due_on]
             ) do
          {:ok, %PaymentReminder{id: nil}} ->
            Repo.get_by!(PaymentReminder, instance_id: id, due_on: due_on)

          {:ok, reminder} ->
            reminder

          {:error, reason} ->
            Repo.rollback(reason)
        end
      end
    end)
  end

  defp prepare_request(id, due_on, clock) do
    local = moscow_time(clock.())
    instance = Repo.get(Instance, id)

    if local.hour >= 9 and DateTime.to_date(local) == due_on and
         match?(%Instance{payment_due_on: ^due_on}, instance) do
      {:send, Telegram.chat_id(), "Франшиза «#{instance.name}» должна сегодня оплатить подписку."}
    else
      :defer
    end
  end

  defp moscow_time(now), do: DateTime.add(now, 3 * 3600, :second)
end
