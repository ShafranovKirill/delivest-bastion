defmodule BastionWeb.InstanceLive.ManagedPanel do
  use BastionWeb, :html

  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents

  alias Bastion.{MobileRegistry}

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns =
      assign(
        context,
        :mobile_registry_status,
        MobileRegistry.status(context.mobile_registry, context.node_placement)
      )

    ~H"""
    <section
      :if={@instance.transport == "node" and @tab in ~w(updates backups settings placement history)}
      id={"tab-#{@tab}-panel"}
      class="bs-infra-card bs-infra-section space-y-4"
    >
      <div :if={@tab == "placement"} class="flex flex-wrap items-center justify-between gap-3">
        <h2 class="font-semibold">Управление через Delivest Node</h2>
        <.link
          :if={@node_placement}
          navigate={~p"/nodes/#{@node_placement.node_id}"}
          class="bs-link text-sm"
        >{@node_placement && @node_placement.node.name}</.link>
      </div>
      <p :if={@tab == "placement" && @node_placement} class="text-sm bs-infra-muted">
        Compose-проект {@node_placement.project_name} · 127.0.0.1:{@node_placement.gateway_port} · Фактически {@node_placement.observed_state ||
          "нет данных"} · Цель {@instance.desired_state || "не задана"}
      </p>
      <BastionWeb.InstanceLive.NodeUpdatesPanel.render context={assigns} />
      <div
        :if={@tab == "settings"}
        id="mobile-registry-card"
        class="bs-infra-card bs-infra-section space-y-3"
      >
        <div class="flex flex-wrap items-center justify-between gap-2">
          <h3 class="font-semibold">Мобильные приложения</h3>
          <button
            id="mobile-registry-reconcile"
            type="button"
            class="bs-button bs-button-outline"
            phx-click="mobile_registry_reconcile"
          >Сверить</button>
        </div>
        <p id="mobile-registry-status" class="text-sm bs-infra-muted">
          {mobile_registry_status(@mobile_registry_status)}
        </p>
        <p
          :if={@mobile_registry && @mobile_registry.received_at}
          class="text-xs bs-infra-muted"
        >
          Ревизия {@mobile_registry.registry_revision} · получено {datetime(
            @mobile_registry.received_at
          )} · наблюдалось {datetime(@mobile_registry.observed_at)}
        </p>
        <p
          :if={
            @mobile_registry && @mobile_registry.received_at && @mobile_registry.applications == []
          }
          id="mobile-registry-empty"
          class="text-sm"
        >
          {if @mobile_registry_status == "current",
            do: "Регистраций нет",
            else: "В последнем снимке регистраций не было"}
        </p>
        <p
          :if={
            @mobile_registry && @mobile_registry.applications != [] &&
              @mobile_registry_status != "current"
          }
          class="text-xs bs-infra-muted"
        >
          Регистрации в последнем снимке
        </p>
        <div
          :for={app <- (@mobile_registry && @mobile_registry.applications) || []}
          id={"mobile-app-#{app["app_id"]}"}
          class="border-t border-[var(--bs-border)] pt-3 text-sm space-y-1"
        >
          <p class="font-medium">{app["brand"]} · Android · {app["environment"]}</p>
          <p class="font-mono text-xs">{app["app_id"]} · {app["application_id"]}</p>
          <p>API: {app["api_domain"]} · контракт v{app["api_contract_version"]}</p>
          <p>Подтверждённая публикация: {app["published_version"] || "нет данных"}</p>
          <a
            :if={app["rustore_url"]}
            href={app["rustore_url"]}
            target="_blank"
            rel="noopener noreferrer"
            class="bs-link"
          >RuStore</a>
        </div>
      </div>
      <div :if={@node_placement && @tab in ~w(placement updates)} class="flex flex-wrap gap-2">
        <.link
          :if={@tab == "placement"}
          id="move-franchise"
          navigate={
            ~p"/instances/#{@instance.id}/move?#{if @search == "", do: %{}, else: %{q: @search}}"
          }
          class="bs-button bs-button-outline"
        >Перенести</.link>
        <button
          :if={
            @tab == "updates" && @managed_latest &&
              @managed_latest.version != @node_placement.observed_release
          }
          id="managed-update"
          type="button"
          class="bs-button bs-button-primary"
          phx-click="managed_update"
          phx-value-version={@managed_latest && @managed_latest.version}
          data-action-confirm={"Обновить #{@instance.name} до v#{@managed_latest.version}?"}
        >Обновить Delivest</button>
        <.infrastructure_menu
          :if={@tab == "placement"}
          id="managed-placement-menu"
          label="Действия с размещением"
        >
          <button
            :for={
              {action, label} <- [
                {"status", "Проверить состояние"},
                {"diagnostics", "Запустить диагностику"},
                {"start", "Запустить"},
                {"stop", "Остановить"}
              ]
            }
            type="button"
            class="bs-menu-item"
            phx-click="managed_command"
            phx-value-action={action}
            data-action-confirm={
              if action == "stop", do: "Остановить франшизу? Витрина станет недоступна."
            }
          >{label}</button>
          <button type="button" class="bs-menu-item bs-danger" data-open-dialog="managed-delete">Удалить установку</button>
        </.infrastructure_menu>
      </div>
      <BastionWeb.InstanceLive.NodeSnapshotsPanel.render context={assigns} />
      <% diagnostics =
        if @tab == "placement", do: Enum.find(@node_operations, &(&1.action == "diagnostics")) %>
      <div
        :if={diagnostics}
        id="managed-diagnostics"
        class="bs-infra-card bs-infra-section text-sm"
      >
        <div class="bs-infra-toolbar">
          <div class="flex flex-wrap items-center gap-2">
            Диагностика <.command_status status={diagnostics.status} />
          </div>
          <.technical_detail_button record={diagnostics} label="Результат" />
        </div>
      </div>
      <div
        :if={@tab == "placement"}
        id="managed-creation"
        class="bs-infra-card bs-infra-section text-sm space-y-2"
      >
        <% creation = Enum.find(@node_operations, &(&1.action == "instance_create")) %>
        <p>
          Релиз: {@instance.desired_release || "не выбран"}. Создание: {case creation do
            nil -> "не начато"
            %{progress: %{"stage" => "cancelled"}} -> "отменена"
            op -> op.progress["stage"] || op.status
          end}.
        </p>
        <p
          :if={creation && creation.status == "error" && is_binary(creation.result["reason"])}
          class="bs-danger break-words"
        >
          {creation.result["reason"]}
        </p>
        <div class="flex flex-wrap gap-2">
          <button
            :if={creation && creation.progress["stage"] != "cancelled"}
            id="managed-retry-create"
            class="bs-button bs-button-outline"
            phx-click="managed_retry_create"
          >Повторить создание</button>
          <button
            :if={
              creation && creation.status == "waiting_external" &&
                creation.progress["stage"] in ~w(waiting_dns dns_error)
            }
            id="managed-cancel-create"
            class="bs-button bs-button-outline"
            phx-click="managed_cancel_create"
            data-action-confirm="Отменить заявку до отправки команды агенту? Франшиза, размещение и DNS-записи останутся."
          >Отменить заявку</button>
          <button
            :if={creation && creation.status == "error" && creation.progress["stage"] != "cancelled"}
            id="managed-cleanup"
            class="bs-button bs-button-outline"
            phx-click="managed_cleanup"
            data-action-confirm="Очистить только неудачную установку? Данные остаются на ноде."
          >Очистить неудачную</button>
        </div>
      </div>
      <div
        :if={@tab == "settings"}
        id="managed-domains"
        class="bs-infra-card bs-infra-section space-y-3"
      >
        <h3 class="font-semibold">Адреса</h3>
        <div :if={rollback = Enum.find(@node_operations, &(&1.action == "domain_rollback"))}>
          <p :if={rollback.status in ~w(error unknown)} class="text-sm bs-status-warning">
            Откат адреса не завершён: {rollback.status}. Старый адрес остаётся основным в Bastion.
          </p>
          <button
            :if={rollback.status in ~w(error unknown)}
            id="managed-retry-rollback"
            class="bs-button bs-button-outline"
            phx-click="managed_retry_rollback"
          >Повторить откат</button>
        </div>
        <p class="text-sm bs-infra-muted">
          Добавьте новый домен в разделе «Домены», затем подготовьте его при работающем сайте. После проверки HTTPS откройте адрес в браузере и подтвердите проверку.
        </p>
        <.link navigate={~p"/domains"} class="bs-link text-sm">Реестр доменов</.link>
        <div
          :for={binding <- @domain_bindings}
          id={"binding-#{binding.id}"}
          class="flex flex-wrap items-center gap-2 text-sm bs-infra-card p-3"
        >
          <span>{binding.purpose}: {binding.domain.hostname}</span>
          <.domain_badge state={binding.state} />
          <span :if={binding.primary} class="bs-infra-muted">Основной</span>
          <button
            id={"managed-release-#{binding.id}"}
            type="button"
            class="bs-button bs-button-outline"
            phx-click="managed_release_domain"
            phx-value-binding-id={binding.id}
            data-action-confirm="Освободить этот адрес? Витрина может перестать открываться."
          >Освободить</button>
          <button
            :if={binding.state in ~w(reserved waiting_dns error)}
            class="bs-button bs-button-outline"
            phx-click="managed_prepare_domain"
            phx-value-binding-id={binding.id}
          >Подготовить</button>
          <button
            :if={binding.purpose == "site" and binding.state == "connected" and !binding.primary}
            class="bs-button bs-button-outline"
            phx-click="managed_confirm_browser"
            phx-value-binding-id={binding.id}
            data-action-confirm="Вы открыли новый адрес в браузере и проверили витрину, вход и корзину?"
          >Подтвердить браузер</button>
          <button
            :if={
              binding.purpose == "site" and binding.state == "connected" and !binding.primary and
                binding.observed_records["browser_verification"]
            }
            class="bs-button bs-button-primary"
            data-action-confirm={"Сделать #{binding.domain.hostname} основным адресом франшизы?"}
            phx-click="managed_activate_domain"
            phx-value-binding-id={binding.id}
          >Сделать основным</button>
        </div>
      </div>
      <.infrastructure_dialog
        :if={@tab == "placement" && @node_placement}
        id="managed-delete"
        title="Удалить установку"
        return_focus="managed-placement-menu"
      >
        <p>
          Сначала остановите франшизу и освободите все адреса выше. После подтверждения нода удалит её контейнеры, тома, локальные файлы и маршруты. Внешние резервные копии сохраняются.
        </p>
        <p>ID франшизы: <code>{@instance.id}</code></p>
        <.form
          for={@delete_form}
          id="managed-delete-form"
          phx-submit="managed_delete"
          class="bs-infra-form"
        >
          <.input
            field={@delete_form[:confirm_instance_id]}
            label="Введите ID франшизы"
          />
          <button
            type="submit"
            class="bs-button bs-button-danger"
            disabled={
              @domain_bindings != [] || @instance.desired_state != "stopped" ||
                @node_placement.observed_state != "stopped"
            }
            data-action-confirm="Удалить данные только этой франшизы с ноды?"
          >
            Удалить установку
          </button>
        </.form>
      </.infrastructure_dialog>
      <div :if={@tab == "settings"} class="bs-infra-toolbar">
        <span class="text-sm">Название франшизы</span>
        <button
          id="rename-managed-open"
          type="button"
          class="bs-button bs-button-outline"
          data-open-dialog="rename-managed-dialog"
        >
          Переименовать
        </button>
      </div>
      <.infrastructure_dialog
        :if={@tab == "settings"}
        id="rename-managed-dialog"
        title="Название франшизы"
        return_focus="rename-managed-open"
      >
        <.form
          for={@rename_form}
          id="rename-managed-form"
          phx-change="change_managed_name"
          phx-submit="rename_managed"
          class="bs-infra-form"
        >
          <.input field={@rename_form[:name]} label="Название франшизы" required />
          <div class="bs-infra-actions">
            <button type="button" class="bs-button bs-button-outline" data-close-dialog>Отмена</button>
            <button type="submit" class="bs-button bs-button-primary">Сохранить</button>
          </div>
        </.form>
      </.infrastructure_dialog>
      <h2 :if={@tab == "history"} class="font-semibold">История операций</h2>
      <p :if={@tab == "history" && @node_operations == []} class="bs-infra-muted text-sm">
        Операций пока нет
      </p>
      <ul :if={@tab == "history" && @node_operations != []} class="bs-technical-list">
        <li :for={operation <- @node_operations} class="bs-infra-toolbar">
          <div class="min-w-0 space-y-1">
            <p class="font-medium text-sm">{technical_action(operation.action)}</p>
            <p class="bs-infra-muted text-xs">
              {datetime(operation.inserted_at)} · {operation.requested_by}
            </p>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <.command_status status={operation.status} />
            <.technical_detail_button record={operation} label="Подробности" />
          </div>
        </li>
      </ul>
    </section>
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
