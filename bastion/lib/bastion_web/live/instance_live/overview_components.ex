defmodule BastionWeb.InstanceLive.OverviewComponents do
  @moduledoc "The franchise list of the overview and the shared franchise row."

  use BastionWeb, :html

  import BastionWeb.Shared.Status
  import BastionWeb.InstanceLive.Components, only: [ago: 1]

  alias Bastion.Fleet
  alias Bastion.Versions
  alias BastionWeb.NodeLive.Status
  alias BastionWeb.Shell

  attr :rows, :list, required: true

  def franchise_list(assigns) do
    ~H"""
    <section id="overview-franchises" class="space-y-3">
      <div class="flex items-center justify-between gap-3">
        <h2 class="text-base font-semibold">Франшизы</h2>
        <.link navigate={~p"/instances"} class="overview-section-link">Все франшизы</.link>
      </div>
      <div class="overview-panel">
        <.empty_state :if={@rows == []}>Франшиз пока нет.</.empty_state>
        <table
          :if={@rows != []}
          id="overview-franchises-table"
          class="overview-table"
          data-slot="table"
        >
          <thead>
            <tr>
              <th scope="col">Франшиза</th>
              <th scope="col">Сайт</th>
              <th scope="col">Версия</th>
              <th scope="col" class="overview-table-actions">Ссылки</th>
            </tr>
          </thead>
          <tbody id="overview-franchise-rows">
            <tr :for={row <- @rows} id={"overview-franchise-#{row.instance.id}"}>
              <td><.franchise_name row={row} /></td>
              <td><.site_state row={row} /></td>
              <td id={"overview-version-#{row.instance.id}"}>
                <.version_cell version={row.version} />
              </td>
              <td class="overview-table-actions">
                <div class="overview-actions">
                  <.links row={row} />
                  <.row_menu
                    id={"franchise-#{row.instance.id}"}
                    title={row.instance.name}
                    path={~p"/instances/#{row.instance.id}"}
                  >
                    <div class="bs-sheet-section">
                      <.site_state row={row} details />
                      <.version_cell version={row.version} />
                      <p :if={row.placement && row.placement.node}>
                        Сервер:
                        <.link navigate={~p"/nodes/#{row.placement.node.id}"} class="bs-link">{row.placement.node.name}</.link>
                      </p>
                    </div>
                  </.row_menu>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  attr :row, :map, required: true

  def franchise_name(assigns) do
    ~H"""
    <div class="min-w-0">
      <.link
        navigate={~p"/instances/#{@row.instance.id}"}
        class="block break-words font-semibold leading-snug hover:underline"
      >
        {@row.instance.name}
      </.link>
    </div>
    """
  end

  attr :row, :map, required: true

  attr :details, :boolean, default: false

  def site_state(assigns) do
    ~H"""
    <div class="space-y-1">
      <div id={if !@details, do: "overview-site-#{@row.instance.id}"}>
        <.status_badge label={@row.state_label} tone={site_tone(@row.state)} />
      </div>
      <div
        :if={@details && @row.checked_at && @row.state != :stopped}
        id={"overview-checked-#{@row.instance.id}"}
        class="text-xs text-base-content/50"
      >
        Проверка {ago(@row.checked_at)}
      </div>
      <div
        :if={@details && @row.reason && @row.state == :down}
        id={"overview-reason-#{@row.instance.id}"}
        class="max-w-56 break-words text-xs text-error"
      >
        {@row.reason}
      </div>
    </div>
    """
  end

  attr :version, :any, required: true

  def version_cell(assigns) do
    {installed, availability} = Versions.lines(assigns.version)
    assigns = assign(assigns, installed: installed, availability: availability)

    ~H"""
    <div class="space-y-0.5 text-sm tabular-nums">
      <div class={[match?({:unverified, nil}, @version) && "text-base-content/50"]}>{@installed}</div>
      <div class={[
        "text-xs",
        Versions.latest_available?(@version) && "font-medium text-primary",
        !Versions.latest_available?(@version) && "text-base-content/50"
      ]}>
        {@availability}
      </div>
    </div>
    """
  end

  attr :row, :map, required: true

  def links(assigns) do
    ~H"""
    <div class="overview-links flex flex-wrap items-center gap-x-4">
      <.external_action
        id={"overview-admin-#{@row.instance.id}"}
        href={@row.admin_url}
        label="Админка"
      />
      <.external_action
        id={"overview-site-link-#{@row.instance.id}"}
        href={@row.site_url}
        label="Сайт"
      />
    </div>
    """
  end

  attr :nodes, :list, required: true
  attr :resources, :map, required: true

  def server_list(assigns) do
    ~H"""
    <section id="overview-servers" class="space-y-3">
      <div class="flex items-center justify-between gap-3">
        <h2 class="text-base font-semibold">Серверы</h2>
        <.link navigate={~p"/nodes"} class="overview-section-link">Все серверы</.link>
      </div>
      <div class="overview-panel">
        <.empty_state :if={@nodes == []}>Нет подключённых серверов.</.empty_state>
        <table :if={@nodes != []} id="overview-servers-table" class="overview-table" data-slot="table">
          <thead>
            <tr>
              <th scope="col">Сервер</th>
              <th scope="col">Связь</th>
              <th scope="col">Готовность</th>
              <th scope="col">Ресурсы</th>
              <th scope="col" class="overview-more-heading"><span class="sr-only">Действия</span></th>
            </tr>
          </thead>
          <tbody>
            <.server_row :for={node <- @nodes} node={node} resources={@resources[node.id]} />
          </tbody>
        </table>
      </div>
    </section>
    """
  end

  attr :node, :any, required: true
  attr :resources, :map, required: true

  defp server_row(assigns) do
    assigns =
      assign(assigns,
        connection: Status.connection_label(assigns.node),
        readiness: Status.readiness_label(assigns.node)
      )

    ~H"""
    <tr id={"overview-node-#{@node.id}"}>
      <td class="overview-server-name">
        <.link
          navigate={~p"/nodes/#{@node.id}"}
          class="block break-words font-semibold hover:underline"
        >
          {@node.name}
        </.link>
      </td>
      <td>
        <.status_badge label={@connection} tone={Status.tone(@connection)} />
      </td>
      <td>
        <.status_badge label={@readiness} tone={Status.tone(@readiness)} />
        <p :if={@node.maintenance} class="overview-detail">Обслуживание</p>
      </td>
      <td class="overview-server-resources">
        <dl class="overview-metrics tabular-nums">
          <div>
            <dt>CPU</dt><dd>{metric(@resources.cpu, "%")}</dd>
          </div>
          <div>
            <dt>RAM</dt><dd>{Fleet.capacity(@resources.ram)}</dd>
          </div>
          <div>
            <dt>Диск</dt><dd>{Fleet.capacity(@resources.disk)}</dd>
          </div>
        </dl>
        <p :if={@node.sampled_at && @resources.fresh} class="overview-detail">
          Замер {ago(@node.sampled_at)}
        </p>
        <p :if={@resources.warnings != []} class="mt-1 text-xs text-warning">
          {Enum.join(@resources.warnings, " · ")}
        </p>
      </td>
      <td class="overview-server-actions">
        <.row_menu id={"node-#{@node.id}"} title={@node.name} path={~p"/nodes/#{@node.id}"}>
          <div class="bs-sheet-section">
            <p :if={@node.version}>Node {@node.version}</p>
            <p>Связь: {@connection}</p>
            <p :if={@node.last_seen_at}>Последнее соединение {ago(@node.last_seen_at)}</p>
            <p>Готовность: {@readiness}</p>
            <p :if={@node.maintenance}>Обслуживание</p>
            <p :if={@node.sampled_at}>Замер {ago(@node.sampled_at)}</p>
            <p :for={warning <- @resources.warnings} class="text-warning">{warning}</p>
            <dl class="overview-metrics">
              <div>
                <dt>CPU</dt><dd>{metric(@resources.cpu, "%")}</dd>
              </div>
              <div>
                <dt>RAM</dt><dd>{Fleet.capacity(@resources.ram)}</dd>
              </div>
              <div>
                <dt>Диск</dt><dd>{Fleet.capacity(@resources.disk)}</dd>
              </div>
            </dl>
          </div>
        </.row_menu>
      </td>
    </tr>
    """
  end

  slot :inner_block, required: true

  defp empty_state(assigns) do
    ~H"""
    <p class="overview-empty flex items-center gap-2" data-slot="empty">
      <.icon name="folder-open" class="size-4 shrink-0" />{render_slot(@inner_block)}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :path, :string, required: true
  slot :inner_block, required: true

  defp row_menu(assigns) do
    ~H"""
    <div class="bs-row-menu">
      <button
        id={"overview-actions-#{@id}"}
        phx-mounted={JS.ignore_attributes("aria-expanded")}
        type="button"
        class="bs-icon-button"
        data-row-menu
        data-widgets-url={~p"/assets/js/widgets.js"}
        aria-controls={"overview-menu-#{@id}"}
        aria-expanded="false"
        aria-label={"Действия: #{@title}"}
      >
        <.icon name="ellipsis" class="size-4" />
      </button>
      <div
        id={"overview-menu-#{@id}"}
        phx-mounted={JS.ignore_attributes("hidden")}
        class="bs-menu bs-row-menu-panel"
        hidden
        data-slot="dropdown-menu-content"
      >
        <button type="button" class="bs-menu-item" data-open-dialog={"overview-details-#{@id}"}>Подробности</button>
        <.link navigate={@path} class="bs-menu-item">Открыть карточку</.link>
      </div>
    </div>
    <dialog
      id={"overview-details-#{@id}"}
      phx-mounted={JS.ignore_attributes("open")}
      class="bs-dialog bs-sheet"
      aria-labelledby={"overview-detail-title-#{@id}"}
      data-return-focus={"overview-actions-#{@id}"}
      data-slot="sheet-content"
    >
      <div class="bs-dialog-heading">
        <h2 id={"overview-detail-title-#{@id}"}>{@title}</h2>
        <Shell.close_dialog />
      </div>
      <Shell.connection_note />
      {render_slot(@inner_block)}
      <.link navigate={@path} class="bs-button bs-button-outline">Открыть карточку</.link>
    </dialog>
    """
  end

  defp metric(value, _suffix) when not is_number(value), do: "—"
  defp metric(value, suffix), do: "#{round(value)}#{suffix}"
end
