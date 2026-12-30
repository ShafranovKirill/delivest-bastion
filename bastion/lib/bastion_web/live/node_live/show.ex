defmodule BastionWeb.NodeLive.Show do
  use BastionWeb, :live_view

  import Ecto.Query

  alias BastionWeb.Shared.Page
  alias Bastion.{Fleet, NodeMaintenance, Nodes}
  alias BastionWeb.NodeLive.Status
  alias Bastion.Snapshots.Snapshot
  alias Bastion.Repo
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Nodes.subscribe()
      Process.send_after(self(), :refresh_resources, 15_000)
    end

    case Nodes.get_node(id) do
      nil ->
        {:ok, socket |> put_flash(:error, "Сервер не найден") |> push_navigate(to: ~p"/nodes")}

      node ->
        {:ok,
         socket
         |> assign(
           page_title: node.name,
           node: node,
           registration_token: nil,
           created_instance_id: nil,
           form_feedback: %{}
         )
         |> load()}
    end
  end

  @impl true
  def handle_params(params, _, socket),
    do:
      {:noreply,
       assign(socket,
         listing: Page.params(params),
         base: ~p"/nodes/#{socket.assigns.node.id}/placements"
       )}

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"] do
    path = Page.change(socket.assigns.base, socket.assigns.listing, event, params)
    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  def handle_event("toggle_maintenance", %{"enabled" => enabled}, socket) do
    node = socket.assigns.node

    case NodeMaintenance.set(node.id, enabled == "true", socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, load(socket)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Не удалось изменить режим обслуживания")}
    end
  end

  def handle_event("reset_registration", _, socket) do
    case Nodes.reset_registration(socket.assigns.node) do
      {:ok, node, token} ->
        {:noreply,
         socket |> assign(node: node, registration_token: token) |> feedback(:registration, nil)}

      _ ->
        {:noreply, feedback(socket, :registration, {:error, "Не удалось создать токен"})}
    end
  end

  def handle_event("revoke", _, socket) do
    case Nodes.revoke(socket.assigns.node) do
      {:ok, node} ->
        {:noreply,
         socket
         |> assign(node: node, registration_token: nil)
         |> put_flash(:info, "Доступ ноды отозван")}

      _ ->
        {:noreply, put_flash(socket, :error, "Не удалось отозвать доступ")}
    end
  end

  def handle_event("prepare", %{"placement" => attrs}, socket) do
    hosts =
      %{"site" => attrs["site_host"], "api" => attrs["api_host"]}
      |> Map.reject(fn {_key, value} -> value in [nil, ""] end)

    case Nodes.prepare_instance(
           socket.assigns.node.id,
           attrs["instance_id"],
           attrs["name"],
           hosts,
           attrs["project_name"],
           parse_port(attrs["gateway_port"])
         ) do
      {:ok, placement} ->
        {:noreply,
         socket
         |> assign(created_instance_id: placement.instance_id)
         |> load()
         |> feedback(:placement, {:info, "Франшиза подготовлена"})}

      {:error, reason} ->
        {:noreply,
         feedback(
           socket,
           :placement,
           {:error, "Не удалось подготовить франшизу: #{inspect(reason)}"}
         )}
    end
  end

  def handle_event("command", %{"instance-id" => id, "action" => action}, socket) do
    case Nodes.queue(id, action, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> load() |> put_flash(:info, "Команда поставлена в очередь")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Команда не принята: #{inspect(reason)}")}
    end
  end

  def handle_event("protection_apply", %{"ban" => params}, socket) do
    placement = Enum.find(socket.assigns.placements, &(&1.instance_id == params["instance_id"]))

    if placement do
      args = %{
        "ban_id" => Ecto.UUID.generate(),
        "placement_id" => placement.instance_id,
        "scope" => params["scope"],
        "target" => params["target"],
        "route" => if(params["scope"] == "route", do: params["route"], else: ""),
        "client_ip" => params["client_ip"],
        "reason" => "manual",
        "source" => "bastion",
        "expires_at" => DateTime.utc_now() |> DateTime.add(900) |> DateTime.to_iso8601()
      }

      case Nodes.queue(
             placement.instance_id,
             "protection_http_apply_v1",
             socket.assigns.current_admin,
             args
           ) do
        {:ok, _} ->
          {:noreply,
           socket |> load() |> put_flash(:info, "Блокировка поставлена в очередь на 15 минут")}

        {:error, _} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Блокировка не принята. Проверьте адрес, домен и режим защиты"
           )}
      end
    else
      {:noreply, put_flash(socket, :error, "Размещение изменилось. Обновите страницу")}
    end
  end

  def handle_event(
        "protection_revoke",
        %{"ban-id" => ban_id, "placement-id" => placement_id},
        socket
      ) do
    placement = Enum.find(socket.assigns.placements, &(&1.instance_id == placement_id))

    case placement &&
           Nodes.queue(
             placement.instance_id,
             "protection_http_revoke_v1",
             socket.assigns.current_admin,
             %{"ban_id" => ban_id, "placement_id" => placement_id}
           ) do
      {:ok, _} ->
        {:noreply, socket |> load() |> put_flash(:info, "Отмена блокировки поставлена в очередь")}

      _ ->
        {:noreply, put_flash(socket, :error, "Блокировка уже истекла или размещение изменилось")}
    end
  end

  def handle_event("retry_install", %{"node" => attrs}, socket) do
    case Nodes.retry_install(socket.assigns.node, attrs) do
      {:ok, _, _} ->
        {:noreply,
         socket |> load() |> put_flash(:info, "Повтор установки запущен") |> feedback(:retry, nil)}

      {:error, reason} ->
        {:noreply, feedback(socket, :retry, {:error, "Повтор не начат: #{inspect(reason)}"})}
    end
  end

  def handle_event("cancel_stalled_install", _, socket) do
    case Nodes.cancel_stalled_install(socket.assigns.node) do
      {:ok, _} ->
        {:noreply, socket |> load() |> put_flash(:info, "Ожидание установки отменено")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Установка уже изменилась. Обновите карточку")}
    end
  end

  def handle_event("public_addresses", %{"node" => attrs}, socket) do
    case Nodes.update_public_addresses(socket.assigns.node, attrs) do
      {:ok, _} ->
        {:noreply, socket |> load() |> feedback(:addresses, {:info, "Адреса сохранены"})}

      {:error, _} ->
        {:noreply, feedback(socket, :addresses, {:error, "Укажите публичный IP-адрес"})}
    end
  end

  @impl true
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}

  def handle_info(:refresh_resources, socket) do
    Process.send_after(self(), :refresh_resources, 15_000)
    {:noreply, load(socket)}
  end

  defp feedback(socket, form, message) do
    assign(socket, :form_feedback, Map.put(socket.assigns.form_feedback, form, message))
  end

  defp load(socket) do
    node = Nodes.get_node(socket.assigns.node.id)
    operations = Nodes.for_node(node.id)
    placements = Nodes.list_placements(node.id)

    install_operation = Nodes.current_install_operation(node)

    assign(socket,
      measurement_time: DateTime.utc_now(),
      node: node,
      resources: Fleet.node_resources(node),
      protection: get_in(node.metrics || %{}, ["protection"]) || %{},
      observation_rows: Map.get(node.metrics || %{}, "observations", []),
      connection: Status.connection_label(node),
      readiness: Status.readiness_label(node),
      placements: placements,
      latest_backups: latest_backups(placements),
      operations: operations,
      install_operation: install_operation,
      current_operation:
        Enum.find(operations, &(&1.status in ~w(pending running waiting_external))),
      can_retry_install:
        node.ssh_host && !Fleet.connected?(node) &&
          install_operation && install_operation.status in ["error", "unknown"],
      can_cancel_install:
        install_operation && install_operation.status == "unknown" && !Fleet.connected?(node)
    )
  end

  defp latest_backups(placements) do
    ids = Enum.map(placements, & &1.instance_id)

    if ids == [] do
      %{}
    else
      Repo.all(
        from s in Snapshot,
          where: s.instance_id in ^ids and s.kind == "full",
          distinct: s.instance_id,
          order_by: [asc: s.instance_id, desc: s.inserted_at]
      )
      |> Map.new(&{&1.instance_id, &1})
    end
  end

  defp parse_port(value) do
    case Integer.parse(value || "") do
      {port, ""} -> port
      _ -> 0
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :result,
        Page.select(assigns.placements, assigns.listing, fn p ->
          {p.instance.name, p.instance_id}
        end)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path={~p"/nodes/#{@node.id}"}
    >
      <div class="bs-infra-page">
        <nav class="bs-page-tabs" aria-label="Разделы ноды">
          <.link
            :for={
              {action, label} <- [
                show: "Обзор",
                placements: "Размещения",
                metrics: "Метрики",
                history: "История",
                settings: "Настройки"
              ]
            }
            patch={section_path(@node.id, action)}
            aria-current={@live_action == action && "page"}
          >{label}</.link>
        </nav>
        <BastionWeb.Measurement.card
          :if={@live_action == :show}
          target={@node}
          now={@measurement_time}
        />
        <div :if={@live_action in [:settings, :show, :placements]} class="bs-infra-toolbar">
          <div class="flex min-w-0 flex-wrap items-center gap-2">
            <.status_badge :if={@node.maintenance} label="Обслуживание" tone={:warning} />
            <span class="bs-infra-muted text-sm">Node {@node.version || "—"}</span>
          </div>
          <div class="flex flex-wrap items-center gap-2">
            <.button
              id="prepare-placement-open"
              type="button"
              variant="primary"
              data-open-dialog="prepare-placement-panel"
            >
              Подготовить размещение
            </.button>
            <.infrastructure_menu id="node-actions" label="Действия с сервером">
              <button type="button" class="bs-menu-item" data-open-dialog="node-installation">Подробности установки</button>
              <button type="button" class="bs-menu-item" data-open-dialog="node-addresses">Публичные IP</button>
              <button
                id="toggle-node-maintenance"
                type="button"
                class="bs-menu-item"
                data-open-dialog="node-maintenance-confirmation"
              >
                {if @node.maintenance,
                  do: "Разрешить новые размещения",
                  else: "Запретить новые размещения"}
              </button>
              <button
                :if={@can_retry_install}
                type="button"
                class="bs-menu-item"
                data-open-dialog="node-retry"
              >Повторить установку</button>
              <button
                :if={@can_cancel_install}
                type="button"
                class="bs-menu-item"
                data-open-dialog="node-cancel-install"
              >Отменить установку</button>
              <button type="button" class="bs-menu-item" data-open-dialog="node-registration">Новый токен регистрации</button>
              <button type="button" class="bs-menu-item bs-danger" data-open-dialog="node-revoke">Отозвать доступ</button>
            </.infrastructure_menu>
          </div>
        </div>

        <section
          :if={@live_action in [:show, :settings]}
          class="bs-infra-card bs-infra-section"
          aria-label="Состояние сервера"
        >
          <dl class="bs-infra-facts">
            <div>
              <dt class="text-sm bs-infra-muted">Установка</dt><dd id="install-status">
                <.status_badge
                  label={Status.install_label(@node)}
                  tone={Status.tone(Status.install_label(@node))}
                />
              </dd>
            </div>
            <div>
              <dt class="text-sm bs-infra-muted">Связь</dt><dd id="connection-status">
                <.status_badge
                  label={@connection}
                  tone={Status.tone(@connection)}
                />
              </dd>
            </div>
            <div>
              <dt class="text-sm bs-infra-muted">Готовность</dt><dd id="readiness-status">
                <.status_badge
                  label={@readiness}
                  tone={Status.tone(@readiness)}
                />
              </dd>
            </div>
          </dl>
          <p class="bs-infra-muted mt-2 text-xs">
            Последняя связь: {Fleet.time(@node.last_seen_at)} · Франшиз: {length(@placements)}
          </p>
          <p :if={Bastion.Monitoring.silence(@node, DateTime.utc_now())}>
            {Bastion.Monitoring.silence(@node, DateTime.utc_now())}
          </p>
          <p :if={@node.maintenance} id="node-maintenance" class="mt-2 text-sm text-warning">
            Новые размещения приостановлены. Действующие установки продолжают работать.
          </p>
          <p :if={@node.install_error || Status.check_failures(@node) != []} class="mt-2 text-sm">
            <button
              id="node-installation-open"
              type="button"
              class="bs-link bs-danger"
              data-open-dialog="node-installation"
            >
              Подробности ошибки установки или проверки
            </button>
          </p>
          <div class="mt-3 flex flex-wrap items-center gap-2">
            <p :if={@current_operation} class="text-sm">
              Текущая операция: {operation_label(@current_operation.action)} · {operation_status(
                @current_operation.status
              )}
            </p>
            <.button
              id="node-operations-open"
              type="button"
              variant="outline"
              data-open-dialog="node-operations"
            >
              Операции сервера
            </.button>
          </div>
        </section>

        <section
          :if={@live_action == :metrics}
          class="bs-infra-card bs-infra-section"
          aria-label="Ресурсы и сертификаты"
        >
          <h2 class="font-semibold">Ресурсы сервера</h2>
          <p class="text-sm bs-infra-muted">Замер: {Fleet.time(@node.sampled_at)}</p>
          <p :for={warning <- @resources.warnings} class="text-sm text-warning">{warning}</p>
          <div :if={@node.sampled_at} class="bs-infra-facts mt-3">
            <div>
              <span class="text-sm bs-infra-muted">CPU</span><p class="font-semibold">
                {percent(@node.metrics["cpu_percent"])} · {count(@node.metrics["cpus"])} ядер
              </p>
            </div>
            <div>
              <span class="text-sm bs-infra-muted">RAM доступно</span><p class="font-semibold">
                {gigabytes(get_in(@node.metrics, ["memory", "available_kb"]))} из {gigabytes(
                  get_in(@node.metrics, ["memory", "total_kb"])
                )}
              </p>
            </div>
            <div>
              <span class="text-sm bs-infra-muted">Диск</span><p
                :for={disk <- List.wrap(@node.metrics["disks"])}
                class="font-semibold"
              >
                {disk["filesystem"]}: {gigabytes(disk["free_kb"])} свободно · {percent(
                  disk["used_percent"]
                )} занято
              </p><p :if={List.wrap(@node.metrics["disks"]) == []}>Нет данных</p>
            </div>
          </div>
          <div class="bs-infra-divider" id="node-protection-status">
            <h2 class="font-semibold">Защита SSH и HTTP</h2>
            <p>
              SSH: {protection_state(get_in(@protection, ["ssh", "state"]))} · активных: {get_in(
                @protection,
                ["ssh", "active_bans"]
              ) || "—"}
            </p>
            <p>
              HTTP: {protection_state(get_in(@protection, ["http", "state"]))} · активных: {get_in(
                @protection,
                ["http", "active_bans"]
              ) || "—"}
            </p>
            <p class="text-sm bs-infra-muted">В режиме наблюдения блокировки не применяются.</p>
            <p class="text-sm bs-infra-muted">
              Счётчики запросов собраны по всему серверу; стандартный журнал nginx не разделяет их по франшизам.
            </p>
            <p
              :if={get_in(@protection, ["http", "observations", "reason"])}
              class="text-sm bs-infra-muted"
            >
              Счётчики недоступны: {get_in(@protection, ["http", "observations", "reason"])}
            </p>
            <p :for={route <- ~w(staff_login client_otp)} class="text-sm bs-infra-muted">
              {protection_route(route)}: запросов {get_in(@protection, [
                "http",
                "observations",
                "routes",
                route,
                "observed"
              ]) || "—"}, отказов {get_in(@protection, [
                "http",
                "observations",
                "routes",
                route,
                "rejected"
              ]) || "—"} за пять минут
            </p>
            <div :for={ban <- List.wrap(@protection["bans"])} class="mt-3">
              <p>
                {ban["id"]} · {ban["target"]} · {ban["route"]} · {ban["reason"]} · до {ban[
                  "expires_at"
                ]}
              </p>
              <button
                :if={ban["state"] == "active" && ban["placement_id"]}
                type="button"
                class="bs-link"
                phx-click="protection_revoke"
                phx-value-ban-id={ban["id"]}
                phx-value-placement-id={ban["placement_id"]}
              >Отменить блокировку</button>
            </div>
            <form
              :if={get_in(@protection, ["http", "state"]) == "enforce"}
              phx-submit="protection_apply"
              class="mt-3 grid gap-2 sm:grid-cols-2"
            >
              <label>Франшиза<select name="ban[instance_id]" required><option value="">
                Выберите
              </option><option :for={p <- @placements} :if={p.state == "active"} value={p.instance_id}>
                {p.instance.name}
              </option></select></label>
              <label>Домен<input name="ban[target]" required placeholder="example.com" /></label>
              <label>Адрес IP<input name="ban[client_ip]" required placeholder="203.0.113.1" /></label>
              <label>Область<select name="ban[scope]"><option value="route">Маршрут</option><option value="domain">
                Домен
              </option></select></label>
              <label>Маршрут<select name="ban[route]"><option value="staff_login">Логин</option><option value="client_otp">
                OTP
              </option></select></label>
              <button type="submit" class="bs-link">Блокировать на 15 минут</button>
            </form>
          </div>
          <div class="bs-infra-divider" id="node-observation-status">
            <h2 class="font-semibold">Наблюдение</h2>
            <p>Свежесть данных: {Fleet.time(@node.sampled_at)}</p>
            <p>
              Внешние вызовы за цикл: {Enum.sum(
                for row <- List.wrap(@node.metrics["external_calls"]),
                    is_map(row),
                    is_number(row["count"]),
                    do: row["count"]
              )}
            </p>
            <p>
              Суммарная задержка вызовов: {Enum.sum(
                for row <- List.wrap(@node.metrics["external_calls"]),
                    is_map(row),
                    is_number(row["duration_ms"]),
                    do: row["duration_ms"]
              )} мс
            </p>
            <p>
              Команды в очереди: {Enum.count(@operations, &(&1.status in ~w(pending running unknown)))}
            </p>
            <p>Нарушения рестарта: {Enum.count(@placements, &(List.wrap(&1.restart_guard) != []))}</p>
            <p :for={row <- List.wrap(@observation_rows)} class="text-sm bs-infra-muted">
              {row["instance_id"]}: возраст наблюдения {get_in(row, ["observation", "age_ms"]) || "—"} мс
            </p>
            <p :for={placement <- @placements} class="text-sm bs-infra-muted">
              <.link navigate={~p"/instances/#{placement.instance_id}/backups"} class="bs-link">{placement.instance.name}</.link>
              · копия: {if snapshot = @latest_backups[placement.instance_id],
                do:
                  "#{snapshot.status} · #{Fleet.time(snapshot.finished_at || snapshot.inserted_at)}",
                else: "нет"}
            </p>
          </div>
          <div class="bs-infra-divider" id="renewal-status">
            <h2 class="font-semibold">Продление сертификатов</h2>
            <p>
              {if get_in(@node.infrastructure, ["renewal", "ok"]) == true,
                do: "Проверено",
                else: "Требует проверки"}
            </p>
            <p>
              Последняя проверка: {get_in(@node.infrastructure, ["renewal", "checked_at"]) ||
                "Нет данных"}
            </p>
            <p :if={get_in(@node.infrastructure, ["renewal", "error"])} class="bs-danger">
              {get_in(@node.infrastructure, ["renewal", "error"])}
            </p>
          </div>
        </section>

        <section
          :if={@live_action in [:show, :placements]}
          class="bs-infra-card"
          aria-labelledby="node-placements-title"
        >
          <h2 id="node-placements-title" class="bs-infra-section font-semibold">
            Франшизы на сервере
          </h2>
          <.data_table
            id="placements"
            base={@base}
            result={@result}
            empty="Нет размещённых франшиз."
          >
            <:heading>
              <th scope="col">Франшиза</th><th scope="col">Размещение</th><th scope="col">
                <span class="sr-only">Действия</span>
              </th>
            </:heading><:row :let={items}>
              <tr :for={placement <- items} id={"node-placement-#{placement.instance_id}"}>
                <td>
                  <.link
                    navigate={~p"/instances/#{placement.instance_id}"}
                    class="bs-link font-semibold"
                  >{placement.instance.name}</.link>
                  <p :for={guard <- placement.restart_guard} class="text-xs text-warning">
                    {if guard["state"] == "tripped",
                      do: "Остановлены автоперезапуски · #{guard["service"]}",
                      else: "Не удалось проверить автоперезапуски"}
                  </p>
                </td>
                <td data-label="Размещение">
                  <p>{placement.observed_state || "Нет данных"}</p>
                  <p class="bs-infra-muted text-xs">
                    {placement.project_name} · 127.0.0.1:{placement.gateway_port}
                  </p>
                </td>
                <td class="bs-infra-row-actions">
                  <.infrastructure_menu
                    id={"placement-actions-#{placement.instance_id}"}
                    label={"Действия: #{placement.instance.name}"}
                  >
                    <.link
                      :if={placement.state == "active" && @node.maintenance}
                      navigate={~p"/instances/#{placement.instance_id}/move"}
                      id={"move-from-node-#{placement.instance_id}"}
                      class="bs-menu-item"
                    >
                      Перенести
                    </.link>
                    <button
                      type="button"
                      class="bs-menu-item"
                      phx-click="command"
                      phx-value-instance-id={placement.instance_id}
                      phx-value-action="status"
                    >
                      Статус
                    </button>
                    <button
                      :for={action <- ~w(stop start)}
                      type="button"
                      class={["bs-menu-item", action == "stop" && "bs-danger"]}
                      data-open-dialog={"placement-#{action}-#{placement.instance_id}"}
                    >
                      {action_label(action)}
                    </button>
                  </.infrastructure_menu>
                  <.infrastructure_confirmation
                    :for={action <- ~w(stop start)}
                    id={"placement-#{action}-#{placement.instance_id}"}
                    title={"#{action_label(action)} «#{placement.instance.name}»?"}
                    description={
                      if action == "stop",
                        do: "Витрина и API станут недоступны до запуска.",
                        else: "Node получит команду запустить сервисы франшизы."
                    }
                    return_focus={"placement-actions-#{placement.instance_id}"}
                  >
                    <.button
                      type="button"
                      variant={if action == "stop", do: "danger", else: "primary"}
                      phx-click="command"
                      phx-value-instance-id={placement.instance_id}
                      phx-value-action={action}
                      data-close-dialog
                    >
                      {action_label(action)}
                    </.button>
                  </.infrastructure_confirmation>
                </td>
              </tr>
            </:row>
          </.data_table>
        </section>
      </div>

      <.infrastructure_dialog
        id="node-installation"
        title="Подробности установки"
        variant="sheet"
        return_focus="node-actions"
      >
        <div class="bs-sheet-section">
          <.status_badge
            label={Status.install_label(@node)}
            tone={Status.tone(Status.install_label(@node))}
          />
          <p :if={@node.ssh_host} class="break-all">
            {@node.ssh_login}@{@node.ssh_host}:{@node.ssh_port} · {@node.ssh_fingerprint}
          </p>
          <p :if={@node.install_error} class="text-sm bs-danger">{@node.install_error}</p>
          <ul
            :if={Status.check_failures(@node) != []}
            id="infrastructure-failures"
            class="text-sm text-warning"
          >
            <li :for={failure <- Status.check_failures(@node)}>{failure}</li>
          </ul>
          <p
            :if={
              @readiness == "Требуется настройка" and
                Status.check_failures(@node) == []
            }
            class="text-sm text-warning"
          >
            Сервер не прислал детали проверок инфраструктуры.
          </p>
          <p>{@node.ssh_login}@{@node.ssh_host}:{@node.ssh_port} · {@node.ssh_fingerprint}</p>
          <p :if={@install_operation} class="bs-infra-muted text-xs">
            Начато: {Fleet.time(@install_operation.inserted_at)}
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.button
            :if={@can_retry_install}
            type="button"
            variant="primary"
            data-open-dialog="node-retry"
            data-close-dialog
          >Повторить установку</.button>
          <.button
            :if={@can_cancel_install}
            type="button"
            variant="outline"
            data-open-dialog="node-cancel-install"
            data-close-dialog
          >Отменить установку</.button>
        </div>
      </.infrastructure_dialog>

      <.infrastructure_dialog
        :if={@can_retry_install}
        id="node-retry"
        title="Повторить установку"
        description="Проверьте адрес и отпечаток сервера. Введите пароль или SSH-ключ заново."
        return_focus="node-actions"
      >
        <.form
          for={to_form(%{}, as: :node)}
          id="retry-node-install"
          phx-submit="retry_install"
          class="bs-infra-form"
        >
          <.input name="node[host]" value={@node.ssh_host} label="Адрес" required />
          <.input name="node[port]" value={@node.ssh_port} type="number" label="Порт" required />
          <.input name="node[login]" value={@node.ssh_login} label="Логин" required />
          <.input
            name="node[fingerprint]"
            value={@node.ssh_fingerprint}
            label="Отпечаток"
            required
          />
          <.input name="node[password]" value="" type="password" label="Пароль" />
          <.input name="node[private_key]" value="" type="textarea" label="Ключ" />
          <.button
            type="submit"
            variant="primary"
            class="justify-self-end"
            phx-disable-with="Запускаем…"
          >Повторить установку</.button>
        </.form>
        <.infrastructure_feedback feedback={@form_feedback[:retry]} />
      </.infrastructure_dialog>

      <.infrastructure_dialog
        id="node-addresses"
        title="Публичные IP"
        return_focus="node-actions"
      >
        <.form
          for={to_form(%{}, as: :node)}
          id="node-public-addresses"
          phx-submit="public_addresses"
          class="bs-infra-form"
        >
          <.input
            name="node[public_ipv4]"
            value={@node.public_ipv4 || ""}
            label="Публичный IPv4"
          />
          <.input
            name="node[public_ipv6]"
            value={@node.public_ipv6 || ""}
            label="Публичный IPv6"
          />
          <.button
            type="submit"
            variant="primary"
            class="justify-self-end"
            phx-disable-with="Сохраняем…"
          >Сохранить IP</.button>
        </.form>
        <.infrastructure_feedback feedback={@form_feedback[:addresses]} />
      </.infrastructure_dialog>

      <.infrastructure_dialog
        id="prepare-placement-panel"
        title="Подготовленная установка"
        description="Укажите постоянный ID из реестра Node и параметры подготовленного Compose-проекта."
        return_focus="prepare-placement-open"
      >
        <p :if={@node.maintenance} class="mt-3 text-sm text-warning">
          Новые размещения приостановлены на время обслуживания.
        </p>
        <.form
          id="prepare-instance"
          for={%{}}
          as={:placement}
          phx-submit="prepare"
          class="bs-infra-form"
        >
          <.input name="placement[instance_id]" value="" label="ID франшизы (UUID)" required />
          <.input name="placement[name]" value="" label="Название франшизы" required />
          <.input name="placement[project_name]" value="" label="Compose-проект" required />
          <.input
            name="placement[gateway_port]"
            value=""
            type="number"
            label="Порт gateway"
            required
          />
          <.input name="placement[site_host]" value="" label="Адрес сайта" />
          <.input name="placement[api_host]" value="" label="Адрес API" />
          <.button
            type="submit"
            variant="primary"
            class="justify-self-end"
            disabled={@node.maintenance}
            phx-disable-with="Готовим…"
          >Подготовить</.button>
        </.form>
        <p :if={@created_instance_id} class="text-sm">
          ID подготовленной франшизы: <code class="select-all">{@created_instance_id}</code>
        </p>
        <.infrastructure_feedback feedback={@form_feedback[:placement]} />
      </.infrastructure_dialog>

      <.infrastructure_confirmation
        id="node-maintenance-confirmation"
        title="Изменить режим обслуживания?"
        description={
          if @node.maintenance,
            do: "Сервер снова сможет принимать новые размещения.",
            else: "Новые размещения будут приостановлены. Действующие установки продолжат работать."
        }
        return_focus="node-actions"
      >
        <.button
          type="button"
          variant="primary"
          phx-click="toggle_maintenance"
          phx-value-enabled={to_string(!@node.maintenance)}
          data-close-dialog
        >Подтвердить</.button>
      </.infrastructure_confirmation>

      <.infrastructure_confirmation
        :if={@can_cancel_install}
        id="node-cancel-install"
        title="Отменить ожидание установки?"
        description="Bastion перестанет ожидать текущую установку. Повторить подключение можно из карточки сервера."
        return_focus="node-actions"
      >
        <.button
          type="button"
          variant="danger"
          phx-click="cancel_stalled_install"
          data-close-dialog
        >Отменить установку</.button>
      </.infrastructure_confirmation>

      <.infrastructure_dialog
        id="node-registration"
        title="Новый токен регистрации"
        description="Предыдущий токен регистрации будет заменён. Скопируйте новый токен для запуска Node."
        return_focus="node-actions"
      >
        <div :if={@registration_token} class="bs-infra-callout" role="status">
          <code class="block break-all select-all">{@registration_token}</code>
        </div>
        <div class="bs-infra-actions mt-4">
          <.button type="button" variant="outline" data-close-dialog>Закрыть</.button>
          <.button
            type="button"
            variant="primary"
            phx-click="reset_registration"
            phx-disable-with="Создаём…"
          >
            {if @registration_token, do: "Заменить токен", else: "Создать токен"}
          </.button>
        </div>
        <.infrastructure_feedback feedback={@form_feedback[:registration]} />
      </.infrastructure_dialog>

      <.infrastructure_confirmation
        id="node-revoke"
        title="Отозвать доступ Node?"
        description="Текущее подключение будет разорвано. Для возвращения сервера в Bastion потребуется новая регистрация."
        return_focus="node-actions"
      >
        <.button type="button" variant="danger" phx-click="revoke" data-close-dialog>Отозвать доступ</.button>
      </.infrastructure_confirmation>

      <section :if={@live_action == :history} class="bs-infra-card bs-infra-section">
        <.link class="bs-link" navigate={~p"/operations?#{%{node: @node.id}}"}>Все операции сервера</.link>
        <.link class="bs-link block" navigate={~p"/monitoring/checks?#{%{target: @node.id}}"}>История связи</.link>
        <.link :for={op <- @operations} class="bs-link block" navigate={~p"/operations/#{op.id}"}>{Fleet.time(
          op.inserted_at
        )} · {operation_label(op.action)} · {operation_status(op.status)}</.link>
      </section>
      <.infrastructure_dialog
        id="node-operations"
        title="Операции сервера"
        variant="sheet"
        return_focus="node-operations-open"
      >
        <.link navigate={~p"/operations?#{%{node: @node.id}}"} class="bs-link text-sm font-medium">Открыть журнал</.link>
        <p :if={@operations == []} class="bs-infra-empty">Операций пока нет.</p>
        <div :for={operation <- Enum.take(@operations, 10)} class="bs-sheet-section">
          <p class="font-semibold">
            {operation_label(operation.action)} · {operation_status(operation.status)}
          </p>
          <p class="bs-infra-muted text-xs">
            {Fleet.time(operation.inserted_at)} · {operation.requested_by || "Система"}
          </p>
          <.link
            :if={operation.instance}
            navigate={~p"/instances/#{operation.instance_id}"}
            class="bs-link"
          >{operation.instance.name}</.link>
          <p :if={operation.result["reason"] || operation.result["message"]}>
            {operation.result["reason"] || operation.result["message"]}
          </p>
        </div>
      </.infrastructure_dialog>
    </Layouts.app>
    """
  end

  defp section_path(id, :show), do: ~p"/nodes/#{id}"
  defp section_path(id, :placements), do: ~p"/nodes/#{id}/placements"
  defp section_path(id, :metrics), do: ~p"/nodes/#{id}/metrics"
  defp section_path(id, :history), do: ~p"/nodes/#{id}/history"
  defp section_path(id, :settings), do: ~p"/nodes/#{id}/settings"

  defp operation_label("provision_node"), do: "Установка Node"
  defp operation_label("node_maintenance"), do: "Режим обслуживания"
  defp operation_label("status"), do: "Проверка статуса"
  defp operation_label("start"), do: "Запуск"
  defp operation_label("stop"), do: "Остановка"
  defp operation_label("protection_http_apply_v1"), do: "Блокировка HTTP"
  defp operation_label("protection_http_revoke_v1"), do: "Отмена блокировки HTTP"
  defp operation_label(action), do: action

  defp protection_state("observe"), do: "наблюдение"
  defp protection_state("enforce"), do: "применение"
  defp protection_state("disabled"), do: "выключено"
  defp protection_state(_), do: "Нет данных"

  defp protection_route("staff_login"), do: "Вход сотрудника"
  defp protection_route("client_otp"), do: "Код клиента"

  defp operation_status("pending"), do: "Ожидает"
  defp operation_status("running"), do: "Выполняется"
  defp operation_status("waiting_external"), do: "Ожидает внешнего условия"
  defp operation_status("ok"), do: "Успешно"
  defp operation_status("error"), do: "Ошибка"
  defp operation_status("unknown"), do: "Результат неизвестен"

  defp action_label("stop"), do: "Остановить"
  defp action_label("start"), do: "Запустить"

  defp percent(value) when is_number(value),
    do: :erlang.float_to_binary(value / 1, decimals: 1) <> "%"

  defp percent(_), do: "Нет данных"
  defp count(value) when is_integer(value), do: value
  defp count(_), do: "—"

  defp gigabytes(value) when is_number(value),
    do: :erlang.float_to_binary(value / 1_048_576, decimals: 1) <> " ГиБ"

  defp gigabytes(_), do: "Нет данных"
end
