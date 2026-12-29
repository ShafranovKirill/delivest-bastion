defmodule Bastion.Telegram do
  @api "https://api.telegram.org"

  def token, do: Application.get_env(:bastion, :telegram_bot_token)
  def chat_id, do: Application.get_env(:bastion, :telegram_chat_id)

  def configured?, do: is_binary(token()) and not is_nil(chat_id())

  # Without a chat id the bot still runs, so it can tell the chat id to whoever writes to it.
  def enabled?,
    do: is_binary(token()) and Application.get_env(:bastion, :telegram_polling, true)

  def polling?, do: enabled?() and not webhook?()
  def webhook?, do: Application.get_env(:bastion, :telegram_transport, :polling) == :webhook
  def webhook_url, do: Application.fetch_env!(:bastion, :telegram_webhook_url)
  def allowed_updates, do: ["message", "callback_query"]

  def webhook_secret do
    secret =
      Application.fetch_env!(:bastion, BastionWeb.Endpoint)
      |> Keyword.fetch!(:secret_key_base)

    :crypto.mac(:hmac, :sha256, secret, "telegram-webhook:" <> token())
    |> Base.url_encode64(padding: false)
  end

  def authenticate_webhook?(supplied) when is_binary(supplied) do
    is_binary(token()) and Plug.Crypto.secure_compare(webhook_secret(), supplied)
  end

  def authenticate_webhook?(_), do: false

  def allowed_chat?(chat_id), do: chat_id() != nil and to_string(chat_id) == to_string(chat_id())

  # Chats with a person have positive ids, groups negative ones.
  def private_chat? do
    case Integer.parse(to_string(chat_id())) do
      {id, ""} -> id > 0
      _ -> false
    end
  end

  def send_message(text, params \\ %{}),
    do: call("sendMessage", Map.merge(%{chat_id: chat_id(), text: text}, params))

  def send_document(filename, content, params \\ %{}) do
    fields =
      params
      |> Map.put_new(:chat_id, chat_id())
      |> Enum.map(fn {key, value} -> {key, encode_field(value)} end)

    call("sendDocument", nil,
      form_multipart:
        fields ++ [document: {content, filename: filename, content_type: "text/plain"}]
    )
  end

  defp encode_field(value) when is_map(value), do: Jason.encode!(value)
  defp encode_field(value), do: to_string(value)

  # A proxy can silently lose a reused TLS tunnel. Close each HTTP/1 connection
  # after the response so the next request starts with a fresh tunnel.
  @retry [
    retry: :transient,
    max_retries: 2,
    retry_delay: 500,
    receive_timeout: 10_000,
    connect_options: [protocols: [:http1], timeout: 3_000],
    headers: [{"connection", "close"}]
  ]

  def call(method, params, opts \\ []) do
    case token() do
      nil ->
        {:error, :not_configured}

      token ->
        case Req.post(
               "#{@api}/bot#{token}/#{method}",
               body(params) ++ @retry ++ opts ++ req_options()
             ) do
          {:ok, %{status: 200, body: %{"ok" => true} = body}} -> {:ok, body["result"]}
          {:ok, %{body: %{"description" => description}}} -> {:error, description}
          {:ok, %{status: status}} -> {:error, "HTTP #{status}"}
          {:error, error} -> {:error, Exception.message(error)}
        end
    end
  end

  # Durable notifications own their retries. A timeout may happen after Telegram
  # accepted the message, so keep transport retries and redirects disabled here.
  def deliver_message(nil, _text), do: {:error, :not_configured}

  def deliver_message(chat_id, text), do: deliver_message(chat_id, text, %{})

  def deliver_message(chat_id, text, extra) do
    case token() do
      nil ->
        {:error, :not_configured}

      token ->
        params = Map.merge(extra, %{chat_id: chat_id, text: text})

        options =
          (body(params) ++ @retry)
          |> Keyword.merge(req_options())
          |> Keyword.merge(retry: false, redirect: false)

        case Req.post("#{@api}/bot#{token}/sendMessage", options) do
          {:ok, %{status: 200, body: %{"ok" => true, "result" => %{"message_id" => message_id}}}}
          when is_integer(message_id) ->
            {:ok, message_id}

          {:ok, %{status: 429, body: %{"parameters" => %{"retry_after" => seconds}}}}
          when is_integer(seconds) and map_size(extra) > 0 ->
            {:error, {:rate_limit, seconds}}

          {:ok, %{status: status, body: %{"ok" => false}}}
          when status in [200, 400, 401, 403, 404, 429] ->
            {:error, {:telegram_rejected, status}}

          _ ->
            :unknown
        end
    end
  end

  defp body(nil), do: []
  defp body(params), do: [json: params]

  def escape(text) do
    text
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  def keyboard(rows) do
    %{
      inline_keyboard:
        Enum.map(rows, fn row ->
          Enum.map(row, fn
            {text, {:url, url}} -> %{text: text, url: url}
            {text, data} -> %{text: text, callback_data: data}
          end)
        end)
    }
  end

  defp req_options, do: Application.get_env(:bastion, :req_options, [])
end
