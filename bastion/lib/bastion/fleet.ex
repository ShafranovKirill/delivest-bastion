defmodule Bastion.Fleet do
  @moduledoc "Shared operational status for the web panel and Telegram."

  import Ecto.Query

  alias Bastion.{Monitoring, Instances, ManagedSnapshots, Nodes, Repo}
  alias Bastion.Monitoring.Incident
  alias Bastion.Maintenance
  alias Bastion.Snapshots.Snapshot

  def node_resources(node, now \\ DateTime.utc_now()) do
    settings = Application.get_env(:bastion, :fleet, [])
    fresh = fresh?(node.sampled_at, now, settings[:metrics_seconds] || 90)
    cpu = node.metrics["cpu_percent"]
    ram = get_in(node.metrics, ["memory", "available_kb"])

    disk =
      node.metrics["disks"]
      |> List.wrap()
      |> Enum.flat_map(fn
        %{"free_kb" => value} when is_number(value) -> [value]
        _ -> []
      end)
      |> Enum.min(fn -> nil end)

    warnings =
      if fresh do
        [
          is_number(cpu) and cpu >= (settings[:cpu_percent] || 90) && "Высокая загрузка CPU",
          is_number(ram) and ram < (settings[:ram_kib] || 524_288) && "Мало свободной RAM",
          is_number(disk) and disk < (settings[:disk_kib] || 5_242_880) && "Мало места на диске"
        ]
        |> Enum.filter(&is_binary/1)
      else
        ["Нет свежих показателей ресурсов"]
      end

    %{
      connected: connected?(node, now),
      fresh: fresh,
      cpu: cpu,
      ram: ram,
      disk: disk,
      warnings: warnings
    }
  end

  def connected?(node, now \\ DateTime.utc_now())
  def connected?(nil, _now), do: false

  def connected?(node, now) do
    is_nil(node.credential_revoked_at) and not is_nil(node.credential_hash) and
      fresh?(node.last_seen_at, now, 90)
  end

  def public_state(instance, kind, now \\ DateTime.utc_now()) do
    cond do
      instance.desired_state == "stopped" or not is_nil(instance.stopped_at) -> :stopped
      Maintenance.active?(instance, now) -> :maintenance
      not fresh?(instance.checked_at, now, 180) -> :unknown
      get_in(instance.external || %{}, [kind, "ok"]) == true -> :ok
      get_in(instance.external || %{}, [kind, "ok"]) == false -> :down
      true -> :unknown
    end
  end

  def instance(instance, now \\ DateTime.utc_now()) do
    placement = Nodes.placement_for(instance.id)
    checked = ManagedSnapshots.last_restore_checked(instance.id)
    latest = ManagedSnapshots.latest(instance.id)

    %{
      site: public_state(instance, "site", now),
      api: public_state(instance, "api", now),
      placement: placement,
      connected: placement && connected?(placement.node, now),
      operation: List.first(Nodes.operations_for(instance.id)),
      backup: backup_state(latest, checked, now),
      checked_backup: checked,
      latest_backup: latest
    }
  end

  def backup_state(latest, checked, now \\ DateTime.utc_now()) do
    settings = Application.get_env(:bastion, :fleet, [])
    max_age = settings[:backup_seconds] || 129_600

    cond do
      is_nil(latest) -> :missing
      not fresh?(latest.finished_at, now, max_age) -> :stale
      is_nil(checked) -> :unverified
      not fresh?(checked.finished_at, now, max_age) -> :stale_verified
      true -> :ok
    end
  end

  def label(:ok), do: "Работает"
  def label(:down), do: "Недоступно"
  def label(:unknown), do: "Нет свежих данных"
  def label(:stopped), do: "Плановая остановка"
  def label(:maintenance), do: "Обслуживание"
  def label(:missing), do: "Нет полной копии"
  def label(:stale), do: "Полная копия устарела"
  def label(:unverified), do: "Восстановление ещё не проверено"
  def label(:stale_verified), do: "Проверенная точка восстановления устарела"

  def time(nil), do: "Нет данных"
  def time(at), do: Calendar.strftime(at, "%d.%m.%Y %H:%M UTC")

  def capacity(value) when is_number(value),
    do: :erlang.float_to_binary(value / 1_048_576, decimals: 1) <> " ГиБ"

  def capacity(_), do: "Нет данных"

  def certificate_warnings(instances, now \\ DateTime.utc_now()) do
    for instance <- instances,
        fresh?(instance.checked_at, now, 180),
        {kind, %{"cert_expires_at" => expiry}} when is_binary(expiry) <- instance.external || %{},
        {:ok, expires_at, _} <- [DateTime.from_iso8601(expiry)],
        seconds = DateTime.diff(expires_at, now),
        seconds < 14 * 86_400,
        do: {instance, kind, expires_at}
  end

  def backup_warnings(instances, now \\ DateTime.utc_now()) do
    managed = Enum.filter(instances, &(&1.transport == "node" and &1.desired_state == "running"))
    ids = Enum.map(managed, & &1.id)
    latest = snapshot_index(ids, false)
    checked = snapshot_index(ids, true)

    for instance <- managed,
        state = backup_state(latest[instance.id], checked[instance.id], now),
        state != :ok,
        do: {instance, state}
  end

  def recent_incidents(limit \\ 10) do
    Repo.all(from i in Incident, order_by: [desc: i.started_at, desc: i.id], limit: ^limit)
  end

  def reconcile(now \\ DateTime.utc_now()) do
    installed = Instances.list_instances()
    placements = Nodes.active_placements()

    for i <- installed,
        p = placements[i.id],
        fresh?(p.observed_at, now, 90),
        !Monitoring.silence(i, now) do
      tripped = Enum.any?(p.restart_guard, &(&1["state"] == "tripped"))

      Repo.transaction(fn ->
        Monitoring.warning(
          "containers:" <> i.id,
          i.name,
          if(tripped, do: "Повторяющиеся сбои контейнеров"),
          now
        )
      end)
    end

    backup_alerts(installed, now)
  end

  defp backup_alerts(instances, now) do
    managed = Enum.filter(instances, &(&1.transport == "node" and &1.desired_state == "running"))
    ids = Enum.map(managed, & &1.id)
    latest = snapshot_index(ids, false)
    checked = snapshot_index(ids, true)

    for i <- managed, !Monitoring.silence(i, now) do
      state = backup_state(latest[i.id], checked[i.id], now)

      if state in [:ok, :stale, :stale_verified] do
        Repo.transaction(fn ->
          Monitoring.warning("backup:" <> i.id, i.name, if(state != :ok, do: label(state)), now)
        end)
      end
    end
  end

  defp snapshot_index(instance_ids, restored) do
    query =
      from s in Snapshot,
        where:
          s.instance_id in ^instance_ids and s.status == "ok" and s.kind == "full" and
            not is_nil(s.node_operation_id),
        distinct: s.instance_id,
        order_by: [desc: s.finished_at, desc: s.id]

    query = if restored, do: where(query, [s], not is_nil(s.restore_checked_at)), else: query
    query |> Repo.all() |> Map.new(&{&1.instance_id, &1})
  end

  defp fresh?(nil, _now, _seconds), do: false

  defp fresh?(at, now, seconds) do
    age = DateTime.diff(now, at)
    age >= -30 and age < seconds
  end
end
