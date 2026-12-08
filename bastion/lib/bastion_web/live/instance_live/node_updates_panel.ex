defmodule BastionWeb.InstanceLive.NodeUpdatesPanel do
  use BastionWeb, :html
  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.PanelHelpers

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = context

    ~H"""
    <div :if={@tab == "updates"} class="space-y-3">
      <div class="bs-infra-toolbar">
        <h2 class="font-semibold">Обновление Delivest</h2>
        <div class="flex flex-wrap gap-2">
          <button
            id="managed-refresh-release"
            type="button"
            class="bs-button bs-button-outline"
            phx-click="refresh_latest"
            disabled={@managed_release_state == :loading}
          >
            Проверить обновления
          </button>
          <a
            :if={@managed_latest}
            href={"https://github.com/ShafranovKirill/delivest/releases/tag/v#{@managed_latest.version}"}
            class="bs-button bs-button-outline"
            target="_blank"
            rel="noopener noreferrer"
          >Что изменилось</a>
        </div>
      </div>
      <dl class="bs-infra-facts">
        <div>
          <dt>Установлен</dt><dd>
            {(@node_placement && @node_placement.observed_release) || "Нет данных"}
          </dd>
        </div>
        <div>
          <dt>Доступное обновление</dt><dd>
            {(@managed_latest && @managed_latest.version) || "Нет данных"}
          </dd>
        </div>
      </dl>
      <p :if={@managed_release_state == :loading} class="bs-infra-muted text-sm" role="status">
        Проверяем каталог релизов…
      </p>
      <p :if={@managed_release_state == :error} class="bs-danger text-sm" role="alert">
        Каталог релизов недоступен. Повторите проверку.
      </p>
      <p :if={@managed_release_state == :current} class="text-sm" role="status">
        Установлена актуальная версия.
      </p>
      <p :if={@managed_release_state == :no_upgrade_path} class="bs-danger text-sm" role="alert">
        Для установленной версии не найден совместимый пакет обновления.
      </p>
      <% update = Enum.find(@node_operations, &(&1.action == "instance_update")) %>
      <div :if={update} id="managed-update-result" class="bs-infra-callout bs-infra-toolbar">
        <div class="flex flex-wrap items-center gap-2">
          <.command_status status={update.status} />
          <span class="text-sm">{update.result["reason"] || update.result["message"] ||
            operation_stage(update)}</span>
        </div>
        <.technical_detail_button record={update} label="Результат" />
      </div>
    </div>
    """
  end

  attr :record, :map, required: true
  attr :label, :string, required: true

  defp technical_detail_button(assigns) do
    ~H"""
    <button
      id={"detail-#{@record.id}"}
      type="button"
      class="bs-button bs-button-outline"
      phx-click="open_technical_detail"
      phx-value-id={@record.id}
      aria-haspopup="dialog"
    >
      {@label}
    </button>
    """
  end
end
