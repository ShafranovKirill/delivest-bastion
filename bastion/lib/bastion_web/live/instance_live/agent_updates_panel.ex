defmodule BastionWeb.InstanceLive.AgentUpdatesPanel do
  use BastionWeb, :html

  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents

  alias Bastion.{Releases}

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = context

    ~H"""
    <section
      :if={@tab == "updates" and @instance.transport != "node"}
      id="tab-updates-panel"
      class="space-y-3"
    >
      <div class="flex flex-wrap items-center justify-between gap-4">
        <.site_version instance={@instance} />
        <div id="instance-actions" class="space-y-2">
          <div id="latest-release" class="text-sm">
            Последняя стабильная:
            <strong>{if @latest_release, do: @latest_release.version, else: "—"}</strong>
            <a
              :if={@latest_release}
              href={"https://github.com/ShafranovKirill/delivest/releases/tag/v#{@latest_release.version}"}
              target="_blank"
              rel="noopener noreferrer"
              class="bs-link ml-2 underline"
            >Что изменилось</a>
            <span :if={@latest_loading?} class="bs-spinner"></span>
            <button
              :if={@latest_error?}
              id="refresh-latest"
              type="button"
              class="bs-button bs-link"
              phx-click="refresh_latest"
            >Повторить проверку</button>
            <p :if={@latest_error?} class="bs-status-warning">
              Не удалось проверить релизы GitHub.
            </p>
          </div>
          <.form for={@release_form} id="release-form" phx-submit="install_release">
            <button
              id="instance-update"
              type="submit"
              class="bs-button bs-button-primary"
              disabled={
                is_nil(@latest_release) || @latest_loading? ||
                  !Releases.newer?(
                    @latest_release.version,
                    confirmed_release(@instance)["version"]
                  ) ||
                  !@instance.online || busy?(@commands) ||
                  "release_manifest_v1" not in @instance.capabilities
              }
              data-action-confirm={@latest_release && "Обновить сайт до v#{@latest_release.version}?"}
            >
              <.icon name="refresh-cw" class="size-4" /> {cond do
                @latest_release -> "Обновить до #{@latest_release.version}"
                @latest_error? -> "Обновление недоступно"
                true -> "Проверяем версию"
              end}
            </button>
          </.form>
          <p
            :if={
              @latest_release &&
                !Releases.newer?(
                  @latest_release.version,
                  confirmed_release(@instance)["version"]
                )
            }
            id="release-current"
            class="text-sm bs-status-success"
          >
            {if @latest_release.version == confirmed_release(@instance)["version"],
              do: "Установлена актуальная версия.",
              else: "Установленная версия новее последней стабильной."}
          </p>
          <p
            :if={"release_manifest_v1" not in @instance.capabilities}
            id="agent-upgrade-required"
            class="text-sm bs-status-warning"
          >
            Сначала обновите агент для установки выбранной версии.
          </p>
        </div>
      </div>
      <button
        id="release-details-open"
        type="button"
        class="bs-button bs-button-outline"
        data-open-dialog="release-details"
      >
        Подробности версии
      </button>
      <.infrastructure_dialog
        id="release-details"
        title="Подробности версии"
        return_focus="release-details-open"
        variant="sheet"
      >
        <div id="release-state" class="bs-sheet-section text-sm space-y-2">
          <p>
            Подтверждённая версия сайта:
            <strong>{confirmed_release(@instance)["version"] || "—"}</strong>
          </p>
          <p>
            Digest server:
            <code>{get_in(confirmed_release(@instance), ["digest", "server"]) || "—"}</code>
          </p>
          <p>
            Digest client:
            <code>{get_in(confirmed_release(@instance), ["digest", "client"]) || "—"}</code>
          </p>
          <p>
            Агент: {get_in(@instance.status || %{}, ["agent", "version"]) ||
              @instance.agent_version || "—"} · digest
            <code>{get_in(@instance.status || %{}, ["agent", "digest"]) || "—"}</code>
          </p>
          <p :if={last_attempt(@instance) != %{}}>
            Последняя попытка: {last_attempt(@instance)["version"] || "—"} · {last_attempt(@instance)[
              "status"
            ] || "выполняется"} · {last_attempt(@instance)["error"]}
          </p>
          <p :if={@last_update_command} id="last-update-command">
            Цель {get_in(@last_update_command.args, ["release", "version"]) || "—"} · команда {@last_update_command.id} · {@last_update_command.status} · {@last_update_command.output}
          </p>
        </div>
      </.infrastructure_dialog>
    </section>
    """
  end
end
