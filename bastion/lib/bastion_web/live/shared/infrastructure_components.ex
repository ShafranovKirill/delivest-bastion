defmodule BastionWeb.Shared.InfrastructureComponents do
  @moduledoc false
  use BastionWeb, :html

  alias BastionWeb.Shell
  import BastionWeb.Shared.Status

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :return_focus, :string, required: true
  attr :variant, :string, default: "dialog", values: ~w(dialog sheet alert)
  attr :close_event, :string, default: nil
  attr :request_close, :boolean, default: false
  attr :step, :integer, default: nil
  slot :inner_block, required: true

  def infrastructure_dialog(assigns) do
    ~H"""
    <dialog
      id={@id}
      phx-mounted={JS.ignore_attributes("open")}
      phx-hook={@close_event && "InfrastructureDialog"}
      class={["bs-dialog", @variant == "sheet" && "bs-sheet", "bs-infra-dialog"]}
      role={@variant == "alert" && "alertdialog"}
      aria-labelledby={"#{@id}-title"}
      aria-describedby={@description && "#{@id}-description"}
      data-return-focus={@return_focus}
      data-close-event={@close_event}
      data-request-close={@request_close && "true"}
      data-slot={if @variant == "sheet", do: "sheet-content", else: "dialog-content"}
    >
      <div class="bs-dialog-heading">
        <h2 id={"#{@id}-title"} data-dialog-step={@step} tabindex={@step && "-1"}>{@title}</h2>
        <Shell.close_dialog :if={@variant != "alert" && !@request_close} />
        <button
          :if={@variant != "alert" && @request_close}
          type="button"
          class="bs-icon-button shrink-0"
          phx-click={@close_event}
          aria-label="Закрыть"
        >
          <.icon name="x" class="size-4" />
        </button>
      </div>
      <Shell.connection_note />
      <p :if={@description} id={"#{@id}-description"} class="bs-infra-muted text-sm">
        {@description}
      </p>
      {render_slot(@inner_block)}
    </dialog>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  def infrastructure_menu(assigns) do
    ~H"""
    <div class="bs-row-menu">
      <.button
        id={@id}
        phx-mounted={JS.ignore_attributes("aria-expanded")}
        type="button"
        variant="icon"
        data-row-menu
        data-infrastructure-menu
        data-widgets-url={~p"/assets/js/widgets.js"}
        aria-controls={"#{@id}-items"}
        aria-expanded="false"
        aria-label={@label}
      >
        <.icon name="ellipsis" class="size-4" />
      </.button>
      <div
        id={"#{@id}-items"}
        phx-mounted={JS.ignore_attributes("hidden")}
        class="bs-menu bs-row-menu-panel bs-infra-menu"
        hidden
        data-slot="dropdown-menu-content"
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :description, :string, required: true
  attr :return_focus, :string, required: true
  slot :inner_block, required: true

  def infrastructure_confirmation(assigns) do
    ~H"""
    <.infrastructure_dialog
      id={@id}
      title={@title}
      description={@description}
      return_focus={@return_focus}
      variant="alert"
    >
      <div class="bs-infra-actions mt-5">
        <.button type="button" variant="outline" data-close-dialog autofocus>
          Отмена
        </.button>
        {render_slot(@inner_block)}
      </div>
    </.infrastructure_dialog>
    """
  end

  def action_confirmation(assigns) do
    ~H"""
    <dialog
      id="infrastructure-action-confirmation"
      phx-mounted={JS.ignore_attributes("open")}
      class="bs-dialog bs-infra-dialog"
      role="alertdialog"
      aria-labelledby="infrastructure-action-title"
      aria-describedby="infrastructure-action-description"
      data-slot="dialog-content"
    >
      <div id="infrastructure-action-copy" phx-update="ignore">
        <div class="bs-dialog-heading">
          <h2 id="infrastructure-action-title">Подтвердите действие</h2>
        </div>
        <p id="infrastructure-action-description" class="bs-infra-muted text-sm"></p>
      </div>
      <Shell.connection_note />
      <div class="bs-infra-actions mt-5">
        <.button type="button" variant="outline" data-close-dialog autofocus>
          Отмена
        </.button>
        <.button type="button" variant="primary" data-accept-action>
          Подтвердить
        </.button>
      </div>
    </dialog>
    """
  end

  attr :state, :string, required: true

  def domain_badge(assigns) do
    ~H"""
    <.status_badge label={domain_state_label(@state)} tone={domain_tone(@state)} />
    """
  end

  defp domain_tone("connected"), do: :success
  defp domain_tone("error"), do: :error
  defp domain_tone("waiting_dns"), do: :warning
  defp domain_tone(state) when state in ~w(reserved preparing_https checking), do: :info
  defp domain_tone(_), do: :muted

  attr :feedback, :any, default: nil

  def infrastructure_feedback(assigns) do
    ~H"""
    <p
      :if={@feedback}
      class={["bs-alert", elem(@feedback, 0) == :error && "bs-danger"]}
      role={if elem(@feedback, 0) == :error, do: "alert", else: "status"}
    >
      {elem(@feedback, 1)}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class="bs-infra-card bs-settings" aria-labelledby={@id}>
      <h2 class="font-semibold" id={@id}>{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end
end
