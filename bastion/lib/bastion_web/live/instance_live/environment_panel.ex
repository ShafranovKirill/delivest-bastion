defmodule BastionWeb.InstanceLive.EnvironmentPanel do
  use BastionWeb, :html
  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = Map.put(context, :env_form, to_form(%{"content" => context.environment.content}))

    ~H"""
    <section id="env" class="bs-infra-card">
      <div class="bs-infra-section gap-3">
        <div class="flex flex-wrap items-start justify-between gap-2">
          <div>
            <h2 class="font-bold">Переменные окружения (.env)</h2>
            <p class="text-xs bs-infra-muted">
              После сохранения прежний файл остаётся в .env.bak, а сервисы пересоздаются с новыми значениями.
              Свои переменные агент подхватит только после ручного перезапуска.
            </p>
          </div>
          <button
            id="env-load"
            type="button"
            class="bs-button bs-button-outline"
            phx-click="env_load"
            disabled={
              !@instance.online || busy?(@commands) || !env_supported?(@instance) ||
                @environment.request_id
            }
          >
            <span :if={@environment.request_id} class="bs-spinner"></span>
            <.icon :if={!@environment.request_id} name="download" class="size-4" />
            {if @environment.loaded?, do: "Открыть редактор", else: "Загрузить"}
          </button>
        </div>
        <div
          :if={missing_env(@instance) != []}
          id="env-missing"
          class="bs-infra-callout flex items-start gap-2 py-2 text-sm"
        >
          <.icon name="triangle-alert" class="size-5" />
          <span>
            В .env нет переменных, которые есть в .env.example новой версии: <span class="font-mono">{Enum.join(missing_env(@instance), ", ")}</span>.
            Добавьте их, если они нужны этому сайту.
          </span>
        </div>
        <p :if={!env_supported?(@instance)} class="text-sm bs-status-warning">
          Агент этого экземпляра не умеет работать с .env, сначала обновите экземпляр.
        </p>

        <.infrastructure_dialog
          id={if @environment.open?, do: "env-editor", else: "env-editor-closed"}
          title="Переменные окружения (.env)"
          return_focus="env-load"
          variant="sheet"
          close_event={if @environment.open?, do: "close_env"}
        >
          <p :if={@environment.request_id} class="bs-infra-muted mt-3 text-sm" role="status">
            Загружаем .env…
          </p>
          <button
            :if={!@environment.request_id}
            id="env-reload"
            type="button"
            class="bs-button bs-button-outline mt-3"
            phx-click="env_reload"
            disabled={!@instance.online || busy?(@commands)}
            data-action-confirm={
              if @environment.loaded?,
                do: "Перечитать .env с сервера? Текст в редакторе будет заменён."
            }
          >Перечитать с сервера</button>
          <.form
            for={
              if @environment.open? && @environment.loaded?,
                do: @env_form,
                else: to_form(%{"content" => ""})
            }
            id="env-form"
            phx-change="env_change"
            phx-auto-recover="recover_env"
            phx-submit="env_save"
            class="bs-infra-form"
            hidden={
              !@environment.open? || !@environment.loaded? || not is_nil(@environment.request_id)
            }
          >
            <input
              type="hidden"
              name="env_open"
              value={if @environment.open? && @environment.loaded?, do: "true", else: "false"}
            />
            <.input
              name="content"
              id="content"
              value={
                if @environment.open? && @environment.loaded?, do: @env_form[:content].value, else: ""
              }
              type="textarea"
              label="Содержимое .env"
              rows="18"
              spellcheck="false"
              autocomplete="off"
              class="bs-input bs-textarea font-mono text-xs leading-relaxed"
            />
            <button
              type="submit"
              class="bs-button bs-button-primary"
              disabled={
                !@environment.open? || !@environment.loaded? || !@instance.online || busy?(@commands) ||
                  not is_nil(@environment.request_id)
              }
              data-action-confirm="Сохранить .env и пересоздать сервисы с новыми значениями?"
            >
              <.icon name="check" class="size-4" /> Сохранить и применить
            </button>
          </.form>
        </.infrastructure_dialog>
      </div>
    </section>
    """
  end
end
