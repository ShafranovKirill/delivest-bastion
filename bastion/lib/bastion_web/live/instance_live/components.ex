defmodule BastionWeb.InstanceLive.Components do
  use BastionWeb, :html

  alias BastionWeb.InstanceLive.Links
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @levels %{
    ok: {:success, "Работает"},
    warning: {:warning, "Предупреждения"},
    down: {:error, "Ошибки"},
    offline: {:muted, "Нет свежих данных"},
    stopped: {:info, "Выключен"},
    maintenance: {:info, "Обслуживание"},
    unknown: {:muted, "Нет данных"}
  }

  attr :level, :atom, required: true

  def health_badge(assigns) do
    {tone, label} = Map.fetch!(@levels, assigns.level)
    assigns = assign(assigns, tone: tone, label: label)

    ~H"""
    <.status_badge label={@label} tone={@tone} />
    """
  end

  attr :id, :string, required: true
  attr :host, :any, required: true
  attr :kind, :string, required: true
  attr :instance_name, :string, required: true

  attr :compact, :boolean, default: false

  def open_link(assigns) do
    url =
      if assigns.kind == "server",
        do: Links.server_url(assigns.host),
        else: Links.client_url(assigns.host)

    label = if assigns.kind == "server", do: "сервер", else: "клиент"
    assigns = assign(assigns, url: url, label: label)

    ~H"""
    <a
      :if={@url}
      id={@id}
      href={@url}
      target="_blank"
      rel="noopener noreferrer"
      aria-label={"Открыть #{@label} #{@instance_name} в новой вкладке"}
      class={[
        "bs-link inline-flex items-center gap-1 text-sm font-medium",
        if(@compact, do: "min-h-7", else: "min-h-9")
      ]}
    >
      {if @kind == "server", do: "Админка", else: "Сайт"}
      <.icon name="arrow-up-right" class="size-3.5" />
    </a>
    <span :if={!@url} id={@id} class="bs-infra-muted text-xs">{if @kind == "server",
      do: "Нет админки",
      else: "Нет сайта"}</span>
    """
  end

  attr :date, :any, required: true

  def payment_date(assigns) do
    assigns =
      assign(
        assigns,
        :days,
        assigns.date && Date.diff(assigns.date, Bastion.PaymentReminderWorker.today())
      )

    ~H"""
    <div :if={@date} class="space-y-0.5 tabular-nums">
      <div class="text-sm font-medium">До {Calendar.strftime(@date, "%d.%m.%Y")}</div>
      <div class={["text-xs", if(@days <= 0, do: "text-error", else: "text-base-content/50")]}>
        <%= cond do %>
          <% @days == 0 -> %>
            Оплата сегодня
          <% @days < 0 -> %>
            Просрочено: {abs(@days)} дн.
          <% true -> %>
            Осталось {@days} дн.
        <% end %>
      </div>
    </div>
    <span :if={!@date} class="text-sm text-base-content/40">Дата не указана</span>
    """
  end

  attr :instance, :any, required: true

  def site_version(assigns) do
    {current, available} = Bastion.Images.site_versions(assigns.instance)

    assigns =
      assign(assigns,
        current: current,
        available: available,
        state: Bastion.Images.up_to_date?(assigns.instance)
      )

    ~H"""
    <div class="space-y-1 text-xs tabular-nums">
      <div :if={@current} class="font-medium">{@current}</div>
      <span :if={!@current} class="text-base-content/40">Версия неизвестна</span>
      <div :if={@available} class="text-primary">Доступна {@available}</div>
      <div :if={!@available} class="text-base-content/50">
        <%= case @state do %>
          <% true -> %>
            Актуальна
          <% false -> %>
            <span class="text-primary">Есть обновление</span>
          <% :unknown -> %>
            Нет результата проверки
        <% end %>
      </div>
    </div>
    """
  end

  attr :online, :boolean, required: true

  def online_dot(assigns) do
    ~H"""
    <span
      class={["inline-block size-2.5 rounded-full", (@online && "bg-success") || "bg-base-300"]}
      title={(@online && "Агент на связи") || "Агент отключён"}
    ></span>
    """
  end

  attr :check, :map, default: nil

  def check(assigns) do
    ~H"""
    <span :if={is_nil(@check)} class="text-base-content/40">—</span>
    <span :if={@check && @check["ok"]} class="text-success whitespace-nowrap">
      {@check["status"]} · {@check["ms"]} мс
    </span>
    <span :if={@check && !@check["ok"]} class="text-error">
      {@check["status"] || @check["error"]}
    </span>
    """
  end

  def ago(nil), do: "никогда"

  def ago(%DateTime{} = at) do
    seconds = DateTime.diff(DateTime.utc_now(), at)

    cond do
      seconds < 60 -> "#{max(seconds, 0)} с назад"
      seconds < 3600 -> "#{div(seconds, 60)} мин назад"
      seconds < 86_400 -> "#{div(seconds, 3600)} ч назад"
      true -> "#{div(seconds, 86_400)} дн назад"
    end
  end

  def datetime(nil), do: "—"
  def datetime(%DateTime{} = at), do: Calendar.strftime(at, "%d.%m.%Y %H:%M:%S UTC")

  def disk_percent(%{status: %{"disk" => %{"used_kb" => used, "total_kb" => total}}})
      when total > 0,
      do: round(used / total * 100)

  def disk_percent(_instance), do: nil

  def format_uptime(uptime) when uptime >= 100, do: "100%"
  def format_uptime(uptime), do: :erlang.float_to_binary(uptime, decimals: 2) <> "%"

  def uptime_class(uptime) when uptime >= 99.9, do: "text-success"
  def uptime_class(uptime) when uptime >= 99, do: "text-warning"
  def uptime_class(_uptime), do: "text-error"

  def cert_days(nil), do: nil

  def cert_days(expires) do
    case DateTime.from_iso8601(expires) do
      {:ok, at, _} -> DateTime.diff(at, DateTime.utc_now(), :day)
      _ -> nil
    end
  end

  defdelegate action_label(action), to: Bastion.Instances

  def command_status_info(status) do
    case status do
      "sent" -> {"Отправлено", :info}
      "pending" -> {"В очереди", :info}
      "running" -> {"Выполняется", :info}
      "waiting_external" -> {"Ожидание", :warning}
      "unknown" -> {"Результат неизвестен", :warning}
      "ok" -> {"Готово", :success}
      "error" -> {"Ошибка", :error}
      other -> {other, :muted}
    end
  end

  attr :status, :string, required: true

  def command_status(assigns) do
    {label, tone} = command_status_info(assigns.status)
    assigns = assign(assigns, label: label, tone: tone)

    ~H"""
    <BastionWeb.Shared.Status.status_badge
      label={@label}
      tone={@tone}
    />
    """
  end
end
