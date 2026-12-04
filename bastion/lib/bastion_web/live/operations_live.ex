defmodule BastionWeb.OperationsLive do
  use BastionWeb, :live_view

  alias Bastion.Nodes

  import BastionWeb.InstanceLive.Components,
    only: [command_status: 1, command_status_info: 1, action_label: 1]

  import BastionWeb.Shared.InfrastructureComponents, only: [infrastructure_dialog: 1]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Nodes.subscribe()
      Nodes.subscribe_operation_updates()
    end

    {:ok, assign(socket, page_title: "Журнал операций")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(query: String.slice(params["q"] || "", 0, 100), detail_id: params["operation"])
     |> load()}
  end

  @impl true
  def handle_event("search", %{"q" => query}, socket) do
    {:noreply,
     push_patch(socket, to: operations_path(String.slice(query, 0, 100), nil), replace: true)}
  end

  def handle_event("close_operation", _, socket) do
    {:noreply, push_patch(socket, to: operations_path(socket.assigns.query, nil), replace: true)}
  end

  @impl true
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}
  def handle_info({:node_operation_updated, _operation}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    operations = Nodes.list_operation_summaries()
    query = socket.assigns.query |> String.trim() |> String.downcase()
    detail = Nodes.find_operation(socket.assigns.detail_id)

    assign(socket,
      operations: Enum.filter(operations, &matches?(&1, query)),
      detail: detail
    )
  end

  defp matches?(_operation, ""), do: true

  defp matches?(operation, query) do
    [
      operation.node.name,
      operation.instance && operation.instance.name,
      operation_label(operation.action),
      operation.action,
      operation.status,
      elem(command_status_info(operation.status), 0),
      operation.requested_by || "Система"
    ]
    |> Enum.any?(fn value -> value && String.contains?(String.downcase(value), query) end)
  end

  defp operations_path(query, id) do
    params = if query == "", do: %{}, else: %{q: query}
    params = if id, do: Map.put(params, :operation, id), else: params
    ~p"/operations?#{params}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/operations"
    >
      <div class="bs-infra-page">
        <.form
          id="operation-search"
          for={%{}}
          phx-change="search"
          phx-submit="search"
          class="bs-franchise-search"
        >
          <.icon name="search" class="size-4" />
          <.input
            id="operation-query"
            name="q"
            type="search"
            value={@query}
            maxlength="100"
            phx-debounce="250"
            aria-label="Поиск операций"
            placeholder="Франшиза, сервер, действие, статус…"
          />
        </.form>

        <div class="bs-infra-card">
          <p :if={@operations == []} class="bs-infra-section bs-infra-muted" role="status">
            {if @query == "", do: "Операций пока нет.", else: "По этому запросу ничего не найдено."}
          </p>
          <table
            :if={@operations != []}
            class="bs-infra-table bs-record-table"
            data-slot="table"
            id="operations"
            aria-label="Журнал операций"
          >
            <thead>
              <tr>
                <th scope="col">Действие</th>
                <th scope="col">Состояние</th>
                <th scope="col">Время</th>
                <th scope="col">Франшиза</th>
                <th scope="col">Сервер</th>
                <th scope="col">Инициатор</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={operation <- @operations} id={"operation-#{operation.id}"}>
                <td>
                  <.link
                    id={"operation-open-#{operation.id}"}
                    patch={operations_path(@query, operation.id)}
                    class="bs-link font-medium underline-offset-4 hover:underline"
                  >{operation_label(operation.action)}</.link>
                </td>
                <td class="bs-record-status"><.command_status status={operation.status} /></td>
                <td data-label="Время">{datetime(operation.inserted_at)}</td>
                <td data-label="Франшиза">
                  <.link
                    :if={operation.instance}
                    navigate={~p"/instances/#{operation.instance_id}"}
                    class="bs-link hover:underline"
                  >
                    {operation.instance.name}
                  </.link>
                  <span :if={!operation.instance}>—</span>
                </td>
                <td data-label="Сервер">
                  <.link navigate={~p"/nodes/#{operation.node_id}"} class="bs-link hover:underline">
                    {operation.node.name}
                  </.link>
                </td>
                <td data-label="Инициатор">{operation.requested_by || "Система"}</td>
              </tr>
            </tbody>
          </table>
        </div>

        <.infrastructure_dialog
          :if={@detail_id}
          id={"journal-detail-#{@detail_id}"}
          title={if @detail, do: operation_label(@detail.action), else: "Операция недоступна"}
          return_focus={if @detail, do: "operation-open-#{@detail.id}", else: "operation-query"}
          variant="sheet"
          close_event="close_operation"
        >
          <div :if={@detail} class="bs-sheet-section">
            <.command_status status={@detail.status} />
            <dl class="bs-infra-facts">
              <div>
                <dt>Запущена</dt><dd>{datetime(@detail.inserted_at)}</dd>
              </div>
              <div :if={@detail.finished_at}>
                <dt>Завершена</dt><dd>{datetime(@detail.finished_at)}</dd>
              </div>
              <div>
                <dt>Инициатор</dt><dd>{@detail.requested_by || "Система"}</dd>
              </div>
              <div>
                <dt>ID операции</dt><dd class="break-all">{@detail.id}</dd>
              </div>
            </dl>
            <h3 class="text-sm font-semibold">Результат</h3>
            <%= if result = result_text(@detail) do %>
              <pre class="bs-technical-output">{result}</pre>
            <% else %>
              <p class="bs-infra-muted text-sm">Результат пока недоступен.</p>
            <% end %>
            <div class="flex flex-wrap gap-2">
              <.link
                :if={@detail.instance}
                navigate={
                  ~p"/instances/#{@detail.instance_id}?#{%{tab: "history", operation: @detail.id}}"
                }
                class="bs-button bs-button-outline"
              >История франшизы</.link>
              <.link navigate={~p"/nodes/#{@detail.node_id}"} class="bs-button bs-button-outline">
                Карточка сервера
              </.link>
            </div>
          </div>
          <p :if={!@detail} class="bs-infra-muted text-sm">Запись не найдена.</p>
        </.infrastructure_dialog>
      </div>
    </Layouts.app>
    """
  end

  defp datetime(time), do: Calendar.strftime(time, "%d.%m.%Y %H:%M UTC")

  defp operation_label("provision_node"), do: "Установка Node"
  defp operation_label("node_maintenance"), do: "Режим обслуживания"
  defp operation_label("instance_create"), do: "Создание франшизы"
  defp operation_label("instance_move"), do: "Перенос франшизы"
  defp operation_label("instance_update"), do: "Обновление"
  defp operation_label("domain_rollback"), do: "Откат адреса"
  defp operation_label("diagnostics"), do: "Диагностика"
  defp operation_label(action), do: action_label(action)

  defp result_text(%{action: "node_maintenance", result: %{"maintenance" => enabled}}),
    do: if(enabled, do: "Новые размещения запрещены", else: "Новые размещения разрешены")

  defp result_text(%{action: action}) when action in ~w(env_read env_write), do: nil
  defp result_text(%{result: result}) when result in [nil, %{}], do: nil
  defp result_text(%{result: result}), do: Jason.encode!(result, pretty: true)
end
