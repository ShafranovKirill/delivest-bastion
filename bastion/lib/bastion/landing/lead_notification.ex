defmodule Bastion.Landing.LeadNotification do
  use Oban.Worker, queue: :checks, max_attempts: 3

  import Ecto.Query
  require Logger
  alias Bastion.{Landing, Repo, Telegram, TelegramDelivery}
  alias Bastion.Landing.{Lead, LeadDelivery}

  # Capture recipients and enqueue in the same transaction that owns the lead.
  def capture_recipients(%Lead{} = lead) do
    with {:ok, _} <- Repo.update(Ecto.Changeset.change(lead, telegram_recipients_captured: true)) do
      Enum.reduce_while(recipient_ids(), :ok, fn chat_id, :ok ->
        case enqueue_delivery(lead.id, chat_id) do
          {:ok, _job} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    end
  end

  def deliveries(lead_id) do
    Repo.all(from d in LeadDelivery, where: d.lead_id == ^lead_id, order_by: d.id)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"lead_delivery_id" => id}}) do
    case Repo.get(LeadDelivery, id) do
      nil -> :ok
      delivery -> TelegramDelivery.deliver(delivery, fn -> prepare_request(delivery) end)
    end
  end

  def perform(%Oban.Job{args: %{"lead_id" => id}, attempt: 1}) do
    case Repo.transaction(fn -> capture_legacy_recipients(id) end) do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def perform(%Oban.Job{args: %{"lead_id" => id}}) do
    case Repo.get(Lead, id) do
      %Lead{telegram_recipients_captured: false} ->
        Logger.warning("Legacy Telegram delivery needs review lead_id=#{id} state=unknown")
        {:cancel, :recipient_snapshot_missing}

      _ ->
        :ok
    end
  end

  defp capture_legacy_recipients(id) do
    case Repo.one(from l in Lead, where: l.id == ^id, lock: "FOR UPDATE") do
      %Lead{telegram_recipients_captured: false} = lead ->
        case capture_recipients(lead) do
          :ok -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end

      _ ->
        :ok
    end
  end

  defp enqueue_delivery(lead_id, chat_id) do
    with {:ok, delivery} <- Repo.insert(%LeadDelivery{lead_id: lead_id, chat_id: chat_id}) do
      Oban.insert(new(%{lead_delivery_id: delivery.id}))
    end
  end

  defp prepare_request(delivery) do
    if lead = delivery.chat_id in recipient_ids() && Repo.get(Lead, delivery.lead_id) do
      snap = Bastion.Landing.Source.read(lead)

      info =
        Enum.join(
          Enum.reject([snap["label"], snap["campaign"], snap["placement"]], &is_nil/1),
          " · "
        )

      url = BastionWeb.Endpoint.url() <> "/leads/#{delivery.lead_id}"

      {:send, delivery.chat_id,
       "Новая заявка с лендинга №#{delivery.lead_id} · #{String.replace(info, ~r/[[:cntrl:]]/u, " ")}\n#{url}"}
    else
      :cancelled
    end
  end

  def retry(lead_id, id) do
    Repo.transaction(fn ->
      allowed = recipient_ids()

      query =
        from d in LeadDelivery,
          where:
            d.id == ^id and d.lead_id == ^lead_id and d.state == "failed" and
              d.chat_id in ^allowed

      case Repo.update_all(query, set: [state: "pending"]) do
        {1, _} -> Oban.insert!(new(%{lead_delivery_id: id}))
        _ -> Repo.rollback(:unavailable)
      end
    end)
  end

  defp recipient_ids do
    ids = Landing.settings().telegram_chat_ids
    ids = if ids == [], do: [Telegram.chat_id()], else: ids

    ids |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1) |> Enum.uniq()
  end
end
