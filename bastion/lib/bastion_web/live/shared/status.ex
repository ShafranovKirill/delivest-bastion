defmodule BastionWeb.Shared.Status do
  @moduledoc "Tones and labels shared by the overview and the other operational screens."

  use BastionWeb, :html

  @site_tones %{
    ok: :success,
    down: :error,
    unknown: :warning,
    maintenance: :info,
    stopped: :muted
  }

  def site_tone(state), do: Map.get(@site_tones, state, :muted)

  @doc """
  Status badge shared by the pages. Labels and tones match the Delivest admin
  `status_badge`: success, info, warning, error and muted (ghost).

  ## Examples

      <.status_badge id="site-1" label="Работает" tone={:success} />
  """
  attr :id, :string, default: nil
  attr :label, :string, required: true
  attr :tone, :atom, default: :muted, values: [:success, :info, :warning, :error, :muted]
  attr :class, :any, default: nil
  attr :rest, :global

  def status_badge(assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "bs-badge",
        @class
      ]}
      data-tone={@tone}
      data-slot="badge"
      {@rest}
    >
      <.icon name={tone_icon(@tone)} class="size-3 shrink-0" />{@label}
    </span>
    """
  end

  defp tone_icon(:success), do: "circle-check"
  defp tone_icon(:info), do: "info"
  defp tone_icon(:warning), do: "triangle-alert"
  defp tone_icon(:error), do: "circle-alert"
  defp tone_icon(:muted), do: "info"

  def domain_state_label("free"), do: "Свободен"
  def domain_state_label("reserved"), do: "Зарезервирован"
  def domain_state_label("waiting_dns"), do: "Ожидаем DNS"
  def domain_state_label("preparing_https"), do: "Готовим HTTPS"
  def domain_state_label("checking"), do: "Проверяем"
  def domain_state_label("connected"), do: "Подключён"
  def domain_state_label("released"), do: "Освобождён"
  def domain_state_label("error"), do: "Ошибка"
  def domain_state_label(_), do: "—"

  def domain_dns_label("external"), do: "Другой DNS-провайдер"
  def domain_dns_label("regru"), do: "REG.RU"
  def domain_dns_label("manual"), do: "Ручной режим"
  def domain_dns_label(_), do: "—"

  @doc "Text button with an external link, e.g. «Админка» or «Сайт»."
  attr :id, :string, required: true
  attr :href, :string, default: nil
  attr :label, :string, required: true
  attr :hint, :string, default: "Адрес ещё не задан"

  def external_action(assigns) do
    ~H"""
    <a
      :if={@href}
      id={@id}
      href={@href}
      target="_blank"
      rel="noopener noreferrer"
      class="inline-flex min-h-9 items-center gap-1 text-sm font-medium text-base-content/70 transition-colors hover:text-primary hover:underline"
    >
      {@label}
      <.icon name="arrow-up-right" class="size-3.5" />
    </a>
    <span
      :if={is_nil(@href)}
      id={@id}
      class="inline-flex min-h-9 items-center text-sm text-base-content/50"
      title={@hint}
    >
      {@label}
    </span>
    """
  end
end
