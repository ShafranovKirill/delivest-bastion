defmodule BastionWeb.OverviewLive do
  use BastionWeb, :live_view

  import BastionWeb.InstanceLive.OverviewComponents

  alias Bastion.{Downtime, Fleet, FranchiseOverview, Instances, Nodes}
  alias BastionWeb.Presence

  @tick :timer.seconds(15)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Nodes.subscribe()
      Instances.subscribe()
      Phoenix.PubSub.subscribe(Bastion.PubSub, Presence.topic())
      :timer.send_interval(@tick, :refresh)
    end

    {:ok, socket |> assign(page_title: "Обзор") |> load()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, load(socket)}
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do: {:noreply, load(socket)}

  def handle_info({event, _record}, socket) when event in [:instance_updated, :instance_deleted],
    do: {:noreply, load(socket)}

  def handle_info({_, _}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    nodes = Nodes.list_nodes()
    instances = Instances.list_instances()
    franchise_rows = FranchiseOverview.rows(instances)

    resources = Map.new(nodes, &{&1.id, Fleet.node_resources(&1)})

    operations = Nodes.list_operations(100)
    fleet_incidents = Fleet.recent_incidents()

    grouped =
      for incident <- fleet_incidents,
          incident.kind == "shared_outage" and is_nil(incident.ended_at),
          instance_id <- Map.keys(incident.affected),
          into: MapSet.new(),
          do: instance_id

    public_history =
      Downtime.recent_incidents(10)
      |> Enum.reject(&(is_nil(&1.ended_at) and MapSet.member?(grouped, &1.instance_id)))

    assign(socket,
      nodes: nodes,
      resources: resources,
      fleet_incidents: fleet_incidents,
      franchise_rows: franchise_rows,
      backup_warnings: Fleet.backup_warnings(instances),
      certificate_warnings: Fleet.certificate_warnings(instances),
      operations: operations,
      recent_errors: operations |> Enum.filter(&(&1.status == "error")) |> Enum.take(10),
      recent_incidents: public_history
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/"
    >
      <.franchise_list rows={@franchise_rows} />
      <.server_list nodes={@nodes} resources={@resources} />

      <section
        :if={@recent_errors != [] or @recent_incidents != [] or @fleet_incidents != []}
        class="rounded-xl border border-base-300 bg-base-100 p-5"
      >
        <div class="flex justify-between">
          <h2 class="font-semibold">Последние ошибки</h2><.link
            navigate={~p"/operations"}
            class="link text-sm"
          >Журнал</.link>
        </div>
        <p
          :for={incident <- @fleet_incidents}
          id={"fleet-incident-#{incident.id}"}
          class="mt-3 text-sm"
        >
          {Fleet.time(incident.started_at)} ·
          <.link navigate={~p"/nodes/#{incident.node.id}"} class="link">{incident.node.name}</.link>
          · {Fleet.incident_label(incident.kind)} · {if incident.ended_at,
            do: "Устранён",
            else: "Активен"}
          <span :if={map_size(incident.affected) > 0}> · {incident.affected
          |> Map.values()
          |> Enum.sort()
          |> Enum.join(", ")}</span>
        </p>
        <p :for={incident <- @recent_incidents} class="mt-3 text-sm">
          {format_time(incident.started_at)} · {incident.instance.name} · {Enum.join(
            incident.problems,
            ", "
          )} · {if incident.ended_at, do: "Устранена", else: "Активна"}
        </p>
        <p :for={operation <- @recent_errors} class="mt-3 text-sm">
          {format_time(operation.inserted_at)} · {(operation.instance && operation.instance.name) ||
            operation.node.name} · {operation.action} · {operation.result["reason"] ||
            "Ошибка выполнения"} · {if resolved?(operation, @operations),
            do: "Устранена",
            else: "Активна"}
        </p>
      </section>
      <section class="rounded-xl border border-base-300 bg-base-100 p-5">
        <h2 class="font-semibold">Резервные копии и сертификаты</h2>
        <p :if={@backup_warnings == [] and @certificate_warnings == []} class="mt-3 text-sm">
          Предупреждений нет.
        </p>
        <p :for={{instance, state} <- @backup_warnings} class="mt-3 text-sm">
          <.link navigate={~p"/instances/#{instance.id}"} class="link">{instance.name}</.link>
          · {Fleet.label(state)}
        </p>
        <p :for={{instance, kind, expires} <- @certificate_warnings} class="mt-3 text-sm">
          <.link navigate={~p"/instances/#{instance.id}"} class="link">{instance.name}</.link>
          · Сертификат {kind} до {Fleet.time(expires)}
        </p>
      </section>
    </Layouts.app>
    """
  end

  defp resolved?(error, operations) do
    Enum.any?(operations, fn operation ->
      operation.status == "ok" and operation.instance_id == error.instance_id and
        operation.action == error.action and
        DateTime.compare(operation.inserted_at, error.inserted_at) == :gt
    end)
  end

  defp format_time(at), do: Calendar.strftime(at, "%d.%m.%Y %H:%M UTC")
end
