defmodule BastionWeb.OperationsLive do
  use BastionWeb, :live_view

  alias Bastion.Nodes
  alias BastionWeb.Shared.Page
  import Ecto.Query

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
    page = Page.params(params)

    node_id =
      case Ecto.UUID.cast(params["node"]) do
        {:ok, n} -> n
        _ -> nil
      end

    base = if node_id, do: ~p"/operations?#{%{node: node_id}}", else: ~p"/operations"

    {:noreply,
     socket
     |> assign(
       query: String.slice(page.q, 0, 100),
       page: page,
       node_id: node_id,
       base: base,
       detail_id: params["id"] || params["operation"]
     )
     |> load()}
  end

  @impl true
  def handle_event("search", %{"q" => query}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         operations_path(
           socket.assigns,
           %{socket.assigns.page | q: String.slice(query, 0, 100), page: 1},
           nil
         ),
       replace: true
     )}
  end

  def handle_event("resize", params, socket),
    do:
      {:noreply,
       push_patch(socket,
         to: Page.change(socket.assigns.base, socket.assigns.page, "resize", params)
       )}

  def handle_event("close_operation", _, socket) do
    {:noreply,
     push_patch(socket,
       to: operations_path(socket.assigns, socket.assigns.page, nil),
       replace: true
     )}
  end

  @impl true
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}
  def handle_info({:node_operation_updated, _operation}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    a = socket.assigns
    dir = if a.page.sort == "asc", do: :desc, else: :asc

    q =
      from o in Nodes.Operation,
        join: n in assoc(o, :node),
        left_join: i in assoc(o, :instance),
        preload: [:node, :instance],
        order_by: [{^dir, o.inserted_at}, {^dir, o.id}],
        select:
          struct(o, [:id, :inserted_at, :action, :status, :node_id, :instance_id, :requested_by])

    q = if a.node_id, do: from(o in q, where: o.node_id == ^a.node_id), else: q
    term = String.downcase(String.trim(a.query))

    q =
      if term == "" do
        q
      else
        like = "%" <> term <> "%"

        actions =
          Bastion.Repo.all(from o in Nodes.Operation, distinct: true, select: o.action)
          |> Enum.filter(&String.contains?(String.downcase(operation_label(&1)), term))

        statuses =
          Enum.filter(
            ~w(pending running waiting_external ok error unknown),
            &String.contains?(String.downcase(elem(command_status_info(&1), 0)), term)
          )

        from [o, n, i] in q,
          where:
            ilike(n.name, ^like) or ilike(i.name, ^like) or ilike(o.action, ^like) or
              ilike(o.status, ^like) or ilike(coalesce(o.requested_by, "Система"), ^like) or
              o.status in ^statuses or o.action in ^actions
      end

    result = Page.query(q, a.page)

    assign(socket,
      result: result,
      operations: result.items,
      detail: Nodes.find_operation(a.detail_id)
    )
  end

  defp operations_path(a, page, id) do
    params =
      Map.reject(
        %{q: page.q, node: a.node_id, page: page.page, size: page.size, sort: page.sort},
        fn {k, v} -> v in [nil, ""] or {k, v} in [page: 1, size: 20, sort: "asc"] end
      )

    if id, do: ~p"/operations/#{id}?#{params}", else: ~p"/operations?#{params}"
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
        <.link :if={@node_id || @query != ""} patch="/operations" class="bs-link">Все операции</.link>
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
                    patch={operations_path(assigns, @result, operation.id)}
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

        <.pagination result={@result} id="operations" base={@base} />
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
              <.button
                :if={@detail.instance}
                navigate={
                  ~p"/instances/#{@detail.instance_id}?#{%{tab: "history", operation: @detail.id}}"
                }
                variant="outline"
              >История франшизы</.button>
              <.button navigate={~p"/nodes/#{@detail.node_id}"} variant="outline">
                Карточка сервера
              </.button>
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
