defmodule BastionWeb.InstanceLive.NodeSnapshotsPanel do
  use BastionWeb, :html
  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = context

    ~H"""
    <div
      :if={@tab == "backups"}
      id="managed-backups"
      class="bs-infra-card bs-infra-section space-y-2 text-sm"
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h3 class="font-semibold">Полная резервная копия</h3>
        <button
          id="managed-snapshot-now"
          type="button"
          class="bs-button bs-button-outline"
          phx-click="managed_snapshot"
          disabled={@managed_snapshot_current && @managed_snapshot_current.status == "pending"}
          data-action-confirm="Создать полную копию? Выбранная франшиза остановится на время копирования."
        >Создать копию</button>
      </div>
      <p :if={@managed_snapshot_current && @managed_snapshot_current.status == "pending"}>
        Копирование выполняется.
      </p>
      <p
        :if={@managed_snapshot_current && @managed_snapshot_current.status == "error"}
        class="bs-danger"
      >
        Последняя попытка завершилась ошибкой: {@managed_snapshot_current.error}
      </p>
      <p :if={@managed_snapshot_latest}>
        Последняя копия: {snapshot_point(@managed_snapshot_latest)} · {format_size(
          @managed_snapshot_latest.size
        )} · целостность архива проверена · {if @managed_snapshot_latest.restore_checked_at,
          do: "восстановление проверено",
          else: "восстановление не проверено"}
      </p>
      <p
        :if={@managed_last_drill}
        id="managed-recovery-drill"
      >
        Автоматическая проверка PostgreSQL и тома медиа · {datetime(@managed_last_drill.drill_at)} · {if @managed_last_drill.drill_status ==
                                                                                                           "ok",
                                                                                                         do:
                                                                                                           "Пройдена",
                                                                                                         else:
                                                                                                           @managed_last_drill.drill_result[
                                                                                                             "reason"
                                                                                                           ]}
      </p>
      <div :if={@managed_snapshot_restore_checked} id="managed-restore-point">
        <p>
          Последняя подтверждённая точка восстановления: {snapshot_point(
            @managed_snapshot_restore_checked
          )}
        </p>
        <.link
          :if={
            !@managed_snapshot_latest ||
              @managed_snapshot_latest.id != @managed_snapshot_restore_checked.id
          }
          href={~p"/backups/snapshots/#{@managed_snapshot_restore_checked.id}/download"}
          class="bs-link"
        >Скачать проверенную копию</.link>
        <code class="block break-all">SHA-256 {@managed_snapshot_restore_checked.checksum}</code>
      </div>
      <.link
        :if={@managed_snapshot_latest}
        id="managed-snapshot-download"
        href={~p"/backups/snapshots/#{@managed_snapshot_latest.id}/download"}
        class="bs-button bs-button-outline"
      >
        Скачать копию
      </.link>
      <code
        :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
        class="block break-all"
      >SHA-256 {@managed_snapshot_latest.checksum}</code>
      <p :if={!@managed_snapshot_latest}>Пригодной копии пока нет.</p>
      <p
        :if={@managed_snapshot_latest && @managed_snapshot_latest.error}
        class="bs-status-warning"
      >
        {@managed_snapshot_latest.error}
      </p>
      <button
        :if={
          @managed_snapshot_latest && @managed_snapshot_latest.restore_checked_at &&
            @managed_snapshot_latest.error
        }
        type="button"
        class="bs-button bs-button-outline"
        phx-click="managed_retry_prune"
      >
        Повторить очистку прежних копий
      </button>
      <button
        :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
        id="managed-restore-check-open"
        type="button"
        class="bs-button bs-button-outline"
        data-open-dialog="managed-restore-check"
      >Отметить проверку восстановления</button>
      <.infrastructure_dialog
        :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
        id="managed-restore-check"
        title="Проверка восстановления"
        return_focus="managed-restore-check-open"
      >
        <.form
          for={@restore_check_form}
          id="managed-restore-check-form"
          phx-submit="managed_restore_checked"
          class="bs-infra-form"
        >
          <input type="hidden" name="snapshot_id" value={@managed_snapshot_latest.id} />
          <.input
            field={@restore_check_form[:evidence]}
            label="Протокол изолированного восстановления"
            required
            minlength="10"
          />
          <button
            type="submit"
            class="bs-button bs-button-outline"
            data-action-key={@managed_snapshot_latest.id}
            data-action-confirm="Подтвердить фактически выполненное восстановление этой копии? После отметки предыдущая копия может быть удалена по политике хранения."
          >
            Подтвердить проверку восстановления
          </button>
        </.form>
      </.infrastructure_dialog>
      <p
        :if={@managed_snapshot_latest && snapshot_stale?(@managed_snapshot_latest)}
        class="bs-status-warning"
      >
        Последней копии больше суток.
      </p>
    </div>
    <div
      :if={@tab == "backups"}
      id="managed-database-backups"
      class="bs-infra-card bs-infra-section space-y-2 text-sm"
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h3 class="font-semibold">Дамп PostgreSQL</h3>
        <button
          id="managed-database-backup-now"
          type="button"
          class="bs-button bs-button-outline"
          phx-click="managed_database_backup"
          disabled={
            !@node_placement || @node_placement.observed_state != "running" ||
              (@managed_database_current &&
                 @managed_database_current.status in ["pending", "uploaded"])
          }
        >Создать дамп</button>
      </div>
      <p class="bs-infra-muted">
        Содержит только базу данных. Для полного восстановления нужна копия с файлами.
      </p>
      <p :if={
        @managed_database_current && @managed_database_current.status in ["pending", "uploaded"]
      }>
        Подготавливается дамп PostgreSQL.
      </p>
      <p
        :if={@managed_database_current && @managed_database_current.status == "error"}
        class="bs-danger"
      >
        Последняя попытка завершилась ошибкой: {@managed_database_current.error}
      </p>
      <p :if={@managed_database_latest}>
        Последний дамп: {snapshot_point(@managed_database_latest)} · {format_size(
          @managed_database_latest.size
        )}
      </p>
      <.link
        :if={@managed_database_latest}
        href={~p"/backups/snapshots/#{@managed_database_latest.id}/download"}
        class="bs-button bs-button-outline"
      >Скачать дамп</.link>
    </div>
    """
  end
end
