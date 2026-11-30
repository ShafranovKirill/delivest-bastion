defmodule BastionWeb.Shared.Status do
  @moduledoc "Tones and labels shared by the overview and the other operational screens."

  use BastionWeb, :html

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
        "badge whitespace-nowrap",
        tone_class(@tone),
        @class
      ]}
      {@rest}
    >{@label}</span>
    """
  end

  def tone_class(:success), do: "badge-success"
  def tone_class(:info), do: "badge-info"
  def tone_class(:warning), do: "badge-warning"
  def tone_class(:error), do: "badge-error"
  def tone_class(:muted), do: "badge-ghost text-base-content/60"
end
