defmodule BastionWeb.InstanceLive.SettingsPanel do
  use BastionWeb, :html

  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  alias Bastion.{Images, Maintenance, Releases}

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = context

    ~H"""
    <section
      :if={@tab == "settings" and @instance.transport != "node"}
      id="tab-settings-panel"
      class="space-y-3"
    >
      <div class="flex flex-wrap gap-2">
        <button
          :if={!Maintenance.active?(@instance)}
          id="maintenance-open"
          type="button"
          class="bs-button bs-button-outline"
          phx-click="maintenance_toggle"
          aria-haspopup="dialog"
        >Обслуживание</button>

        <.infrastructure_dialog
          :if={@maintenance_open? && !Maintenance.active?(@instance)}
          id="maintenance-dialog"
          title="Режим обслуживания"
          return_focus="maintenance-open"
          close_event="maintenance_toggle"
        >
          <.form
            :if={@maintenance_open? && !Maintenance.active?(@instance)}
            for={@maintenance_form}
            id="maintenance-form"
            phx-submit="maintenance_start"
            class="bs-infra-form"
            data-action-confirm="Включить режим обслуживания? Простои в это время не будут учитываться, но сервис продолжит работать."
          >
            <p class="w-full text-xs bs-infra-muted">
              Сайты продолжат работать. Плановый период исключается из расчёта доступности и завершится автоматически.
            </p>
            <.input
              field={@maintenance_form[:minutes]}
              type="select"
              label="Длительность обслуживания"
              options={[
                {"15 минут", "15"},
                {"30 минут", "30"},
                {"60 минут", "60"},
                {"120 минут", "120"}
              ]}
            />
            <button id="maintenance-start" type="submit" class="bs-button bs-button-outline">Включить на выбранное время</button>
          </.form>
        </.infrastructure_dialog>
        <button
          :if={start_needed?(@instance)}
          id="instance-start"
          type="button"
          class="bs-button bs-button-outline"
          phx-click="command"
          phx-value-action="start"
          disabled={!@instance.online || busy?(@commands)}
        >
          Включить
        </button>
      </div>
      <BastionWeb.InstanceLive.EnvironmentPanel.render context={assigns} />

      <section id="agent" class="bs-infra-card">
        <div class="bs-infra-section gap-3">
          <div class="flex flex-wrap items-start justify-between gap-2">
            <div>
              <h2 class="font-bold">Агент</h2>
              <p class="text-xs bs-infra-muted">
                Версия {@instance.agent_version || "—"} · образ
                <span class="font-mono">{agent_revision(@instance)}</span>
                <.status_badge
                  :if={Images.agent_outdated?(@instance)}
                  label="есть новее"
                  tone={:info}
                />
              </p>
              <p class="text-xs bs-infra-muted">
                Агент скачает свой новый образ и пересоздаст себя, заодно подхватит новый .env.
                Сайт при этом работает, бастион на несколько секунд потеряет связь с агентом.
              </p>
            </div>
            <.form
              :if={
                "agent_update" in @instance.actions and
                  "release_manifest_v1" in @instance.capabilities
              }
              for={@agent_release_form}
              id="agent-release-form"
              phx-submit="install_agent_release"
              class="flex flex-wrap items-end gap-2"
            >
              <button
                id="agent-update"
                type="submit"
                class="bs-button bs-button-outline"
                disabled={
                  is_nil(@latest_release) || @latest_loading? ||
                    !Releases.newer?(
                      @latest_release.version,
                      get_in(@instance.status || %{}, ["agent", "version"]) ||
                        @instance.agent_version
                    ) ||
                    !@instance.online || busy?(@commands)
                }
                data-action-confirm={
                  @latest_release && "Обновить агента до v#{@latest_release.version}?"
                }
              >
                <.icon name="refresh-cw" class="size-4" /> {cond do
                  @latest_release -> "Обновить агента до #{@latest_release.version}"
                  @latest_error? -> "Обновление недоступно"
                  true -> "Проверяем версию"
                end}
              </button>
            </.form>
            <p :if={@latest_error?} class="text-sm bs-status-warning">
              Не удалось проверить релизы.
              <button type="button" phx-click="refresh_latest" class="bs-button bs-link">Повторить</button>
            </p>
            <button
              :if={
                "agent_update" in @instance.actions and
                  "release_manifest_v1" not in @instance.capabilities
              }
              id="agent-update"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="command"
              phx-value-action="agent_update"
              disabled={!@instance.online || busy?(@commands)}
              data-action-confirm="Обновить агент до версии с поддержкой выбора релиза?"
            >
              <.icon name="refresh-cw" class="size-4" /> Обновить агента
            </button>
          </div>
          <p :if={"agent_update" not in @instance.actions} class="text-sm bs-status-warning">
            Этот агент не умеет обновлять себя. Один раз обновите его на сервере:
            <code class="font-mono text-xs">docker compose pull agent && docker compose up -d agent</code>
          </p>
        </div>
      </section>

      <section id="instance-management" class="bs-infra-card bs-infra-section bs-infra-toolbar">
        <h2 class="font-semibold">Управление</h2>
        <.infrastructure_menu id="agent-actions-menu" label="Действия с франшизой">
          <button
            id="instance-restart"
            type="button"
            class="bs-menu-item"
            phx-click="command"
            phx-value-action="restart"
            disabled={!@instance.online || busy?(@commands)}
            data-action-confirm="Перезапустить сайт?"
          >Перезапустить</button>

          <button
            id="instance-stop"
            type="button"
            class="bs-menu-item bs-danger"
            phx-click="command"
            phx-value-action="stop"
            disabled={!@instance.online || busy?(@commands)}
            data-action-confirm="Выключить сайт? Агент останется на связи."
          >
            Выключить сайт
          </button>
          <button
            id="delete-instance"
            type="button"
            class="bs-menu-item bs-danger"
            phx-click="delete"
            data-action-confirm="Удалить экземпляр из бастиона? Если агент снова подключится, экземпляр появится заново."
          >
            Удалить из бастиона
          </button>
        </.infrastructure_menu>
      </section>
    </section>
    """
  end
end
