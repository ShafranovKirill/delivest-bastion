defmodule Bastion.TelegramDelivery do
  @moduledoc false

  import Ecto.Query
  require Logger
  alias Bastion.{Repo, Telegram}

  @stale_after_seconds 120

  def deliver(%schema{id: id} = delivery, prepare) do
    if Repo.in_transaction?() do
      {:error, :transaction_open}
    else
      claim_and_deliver(schema, id, delivery, prepare)
    end
  end

  defp claim_and_deliver(schema, id, delivery, prepare) do
    claim =
      from d in schema,
        where: d.id == ^id and d.state in ["pending", "failed"]

    now = DateTime.utc_now(:second)

    case Repo.update_all(claim, set: [state: "sending", attempted_at: now]) do
      {1, _} -> finish(delivery, prepare_request(prepare))
      {0, _} -> :ok
    end
  end

  defp prepare_request(prepare) do
    case prepare.() do
      {:send, chat_id, text} -> Telegram.deliver_message(chat_id, text)
      :cancelled -> :cancelled
      :defer -> :defer
    end
  end

  defp finish(%schema{id: id}, result) do
    {state, message_id, return} =
      case result do
        {:ok, message_id} -> {"delivered", message_id, :ok}
        {:error, reason} -> {"failed", nil, {:error, reason}}
        :unknown -> {"unknown", nil, :ok}
        :cancelled -> {"cancelled", nil, :ok}
        :defer -> {"pending", nil, :ok}
      end

    # The stale check may already have marked this attempt unknown. A late reply
    # from that same attempt can still settle it because unknown is never reclaimed.
    previous_states = if state == "unknown", do: ["sending"], else: ["sending", "unknown"]
    query = from d in schema, where: d.id == ^id and d.state in ^previous_states
    {count, _} = Repo.update_all(query, set: [state: state, telegram_message_id: message_id])
    if count == 1 and state == "unknown", do: log_unknown(schema, id)
    return
  end

  def review_stale(schema, now) do
    cutoff = DateTime.add(now, -@stale_after_seconds, :second)

    query =
      from d in schema,
        where: d.state == "sending" and d.attempted_at <= ^cutoff,
        select: d.id

    {_count, ids} = Repo.update_all(query, set: [state: "unknown"])
    Enum.each(ids, &log_unknown(schema, &1))
  end

  defp log_unknown(schema, id) do
    Logger.warning(
      "Telegram delivery needs review type=#{inspect(schema)} id=#{id} state=unknown",
      delivery_type: schema,
      delivery_id: id,
      delivery_state: "unknown"
    )
  end
end
