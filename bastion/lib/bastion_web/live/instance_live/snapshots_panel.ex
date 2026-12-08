defmodule BastionWeb.InstanceLive.SnapshotsPanel do
  use BastionWeb, :html

  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.PanelHelpers
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  alias Bastion.{Backups}

  attr :context, :map, required: true

  def render(%{context: context}) do
    assigns = context

    ~H"""
    <section
      :if={@tab == "backups" and @instance.transport != "node"}
      id="tab-backups-panel"
      class="space-y-3"
    >
      <section id="full-snapshot" class="bs-infra-card">
        <div class="bs-infra-section gap-3">
          <div class="flex flex-wrap items-start justify-between gap-2">
            <div>
              <h2 class="font-bold">Полный слепок франшизы</h2>
              <p class="text-xs bs-infra-muted">
                База и все файлы. Создаётся ежедневно в 00:30 UTC (03:30 МСК); во время создания сайт останавливается.
                Хранится последняя проверенная копия. Архив содержит приватные файлы и ключи интеграций.
              </p>
            </div>
            <button
              id="snapshot-now"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="full_snapshot"
              disabled={
                !@instance.online || busy?(@commands) || !snapshots_supported?(@instance) ||
                  (@snapshot_current && @snapshot_current.status == "pending")
              }
              data-action-confirm="Создать полный слепок сейчас? На время копирования сайт будет остановлен."
            >
              Создать сейчас
            </button>
          </div>
          <p :if={!snapshots_supported?(@instance)} class="text-sm bs-status-warning">
            Агент этого экземпляра не поддерживает полный слепок.
          </p>
          <p
            :if={@snapshot_current && @snapshot_current.status == "pending"}
            id="snapshot-pending"
            class="text-sm bs-infra-muted"
          >
            Новый слепок создаётся. Последний готовый доступен ниже.
          </p>
          <p
            :if={@snapshot_current && @snapshot_current.status == "error"}
            id="snapshot-error"
            class="text-sm bs-danger"
          >
            Последняя попытка не удалась: {@snapshot_current.error}
          </p>
          <p
            :if={snapshot_stale?(@snapshot_latest)}
            id="snapshot-stale"
            class="text-sm bs-status-warning"
          >
            Последнему готовому слепку больше суток.
          </p>
          <div
            :if={@snapshot_latest}
            id="snapshot-latest"
            class="flex flex-wrap items-center gap-3 text-sm"
          >
            <span>Готовый слепок: {datetime(@snapshot_latest.finished_at)}</span>
            <span>{format_size(@snapshot_latest.size)}</span>
            <.status_badge label="проверен" tone={:success} />
            <.link
              id="snapshot-download"
              href={~p"/backups/snapshots/#{@snapshot_latest.id}/download"}
              class="bs-button bs-button-outline"
            >
              <.icon name="download" class="size-4" /> Скачать
            </.link>
          </div>
          <p :if={!@snapshot_latest} id="snapshot-empty" class="text-sm bs-infra-muted">
            Готового слепка пока нет.
          </p>
        </div>
      </section>
      <section id="backups" class="bs-infra-card">
        <div class="bs-infra-section gap-3">
          <div class="flex flex-wrap items-start justify-between gap-2">
            <div>
              <h2 class="font-bold">Бэкапы базы</h2>
              <p class="text-xs bs-infra-muted">
                Каждый день в 00:00 UTC (03:00 МСК) и перед каждым обновлением, хранятся последние {Backups.keep()}.
                Каждый бэкап бастион целиком читает pg_restore, а если настроено внешнее хранилище, кладёт туда копию.
                Логи сайта в бэкап не входят.
                Восстановить можно из бэкапа этой сети или из своего файла.
                При восстановлении сервер ненадолго выключается, а прежняя база остаётся рядом как
                &lt;имя базы&gt;_before_restore до следующего восстановления.
              </p>
            </div>
            <button
              id="backup-now"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="backup"
              disabled={!@instance.online || busy?(@commands) || !backups_supported?(@instance)}
            >
              <.icon name="database" class="size-4" /> Сделать бэкап
            </button>
          </div>

          <p :if={!backups_supported?(@instance)} class="text-sm bs-status-warning">
            Агент этого экземпляра не умеет делать бэкапы, сначала обновите экземпляр.
          </p>

          <div class="overflow-x-auto">
            <table id="backup-list" class="bs-infra-table">
              <thead>
                <tr>
                  <th>Дата</th><th>Размер</th><th>Состояние</th><th>Инициатор</th><th>Действия</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={backup <- @backups} id={"backup-#{backup.id}"}>
                  <td class="whitespace-nowrap text-xs">{datetime(backup.inserted_at)}</td>
                  <td data-label="Размер" class="tabular-nums">{format_size(backup.size)}</td>
                  <td>
                    <.status_badge :if={backup.status == "ok"} label="готов" tone={:success} />
                    <.status_badge :if={backup.status == "pending"} label="идёт" tone={:info} />
                    <.status_badge
                      :if={backup.status == "error"}
                      label="ошибка"
                      tone={:error}
                    />
                    <span
                      :if={backup.verify_status == "ok"}
                      class="bs-badge"
                      data-tone="muted"
                      title="pg_restore прочитал бэкап целиком, данные заказов на месте"
                    >
                      проверен
                    </span>
                    <span :if={backup.verify_status == "error"} class="bs-badge" data-tone="error">
                      не читается
                    </span>
                    <span
                      :if={backup.offsite_at}
                      class="bs-badge"
                      data-tone="muted"
                      title="Копия лежит во внешнем хранилище"
                    >
                      <.icon name="cloud-upload" class="size-3" /> копия
                    </span>
                    <span
                      :if={backup.error}
                      class="block text-xs bs-danger whitespace-pre-wrap"
                    >
                      {backup.error}
                    </span>
                    <span
                      :if={backup.verify_error || backup.offsite_error}
                      class="block text-xs bs-danger whitespace-pre-wrap"
                    >
                      {backup.verify_error || backup.offsite_error}
                    </span>
                  </td>
                  <td data-label="Инициатор" class="text-xs bs-infra-muted">
                    {backup.requested_by}
                  </td>
                  <td class="bs-infra-row-actions">
                    <.link
                      :if={backup.status == "ok"}
                      href={~p"/backups/#{backup.id}/download"}
                      class="bs-button"
                    >
                      <.icon name="download" class="size-4" /> Скачать
                    </.link>
                    <button
                      :if={backup.status == "ok"}
                      type="button"
                      class="bs-button bs-danger"
                      phx-click="restore"
                      phx-value-backup_id={backup.id}
                      disabled={
                        !@instance.online || busy?(@commands) ||
                          !backups_supported?(@instance)
                      }
                      data-action-confirm={"Восстановить базу #{@instance.name} из бэкапа от #{datetime(backup.inserted_at)}? Всё, что появилось после него, пропадёт из рабочей базы."}
                    >
                      Восстановить
                    </button>
                  </td>
                </tr>
                <tr :if={@backups == []}>
                  <td class="bs-infra-muted">Бэкапов ещё нет</td>
                </tr>
              </tbody>
            </table>
          </div>

          <button
            id="restore-file-open"
            type="button"
            class="bs-button bs-button-outline"
            data-open-dialog="restore-file-panel"
          >
            Загрузить дамп для восстановления
          </button>
          <.infrastructure_dialog
            id="restore-file-panel"
            title="Восстановить из файла"
            return_focus="restore-file-open"
            variant="sheet"
          >
            <.form
              for={@dump_form}
              id="restore-file"
              phx-change="validate_dump"
              phx-submit="restore_file"
              class="bs-infra-form"
            >
              <span class="text-sm bs-infra-muted">
                Восстановить из своего файла: дамп pg_dump -Fc, например скачанный здесь же .dump.
              </span>
              <div class="flex flex-wrap items-center gap-2">
                <label class="bs-button bs-button-outline bs-file-picker">
                  Выбрать файл <.live_file_input upload={@uploads.dump} class="sr-only" />
                </label>
                <button
                  type="submit"
                  class="bs-button bs-danger bs-button-outline"
                  disabled={
                    @uploads.dump.entries == [] || !@instance.online || busy?(@commands) ||
                      !backups_supported?(@instance)
                  }
                  data-action-confirm={"Заменить базу #{@instance.name} базой из файла? Текущие данные пропадут из рабочей базы."}
                >
                  <.icon name="upload" class="size-4" /> Восстановить из файла
                </button>
              </div>
              <div :for={entry <- @uploads.dump.entries} class="text-xs space-y-1">
                <div class="flex items-center gap-2">
                  <span class="font-semibold">{entry.client_name}</span>
                  <span class="bs-infra-muted">{format_size(entry.client_size)}</span>
                  <progress
                    aria-label={"Загрузка #{entry.client_name}"}
                    class="bs-transfer-progress"
                    value={entry.progress}
                    max="100"
                  />
                </div>
                <p :for={error <- upload_errors(@uploads.dump, entry)} class="bs-danger">
                  {upload_error(error)}
                </p>
              </div>
              <p :for={error <- upload_errors(@uploads.dump)} class="bs-danger text-sm">
                {upload_error(error)}
              </p>
            </.form>
          </.infrastructure_dialog>
        </div>
      </section>
    </section>
    """
  end
end
