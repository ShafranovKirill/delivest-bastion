defmodule BastionWeb.InstanceLive.SnapshotPanelActions do
  @moduledoc "Snapshot and backup panel commands for the selected instance."

  alias Bastion.{Backups, ManagedSnapshots, Snapshots}

  def run("backup", _params, assigns) do
    case Backups.start(assigns.instance, assigns.current_admin) do
      {:ok, _} -> {:info, "Агент делает бэкап"}
      {:error, reason} -> {:error, "Бэкап не начат: #{reason}"}
    end
  end

  def run("full_snapshot", _params, assigns) do
    case Snapshots.start(assigns.instance, assigns.current_admin) do
      {:ok, _} -> {:info, "Агент создаёт полный слепок"}
      {:error, reason} -> {:error, "Слепок не начат: #{snapshot_error(reason)}"}
    end
  end

  def run("managed_snapshot", _params, assigns),
    do:
      translate(
        ManagedSnapshots.start(assigns.instance, assigns.current_admin),
        "Нода создаёт полную копию",
        "Копия не начата"
      )

  def run("managed_database_backup", _params, assigns) do
    case ManagedSnapshots.start_database(assigns.instance, assigns.current_admin) do
      {:ok, _} -> {:info, "Нода создаёт дамп PostgreSQL"}
      {:error, :not_running} -> {:error, "Сначала запустите франшизу"}
      {:error, reason} -> {:error, "Дамп не начат: #{inspect(reason)}"}
    end
  end

  def run(
        "managed_restore_checked",
        %{"snapshot_id" => id, "restore_check" => %{"evidence" => evidence}},
        assigns
      ) do
    if assigns.instance.transport == "node" and assigns.managed_snapshot_latest &&
         assigns.managed_snapshot_latest.id == id do
      translate(
        ManagedSnapshots.confirm_restore(id, assigns.current_admin, evidence),
        "Проверка восстановления записана",
        "Проверка не записана"
      )
    else
      {:error, "Выберите текущую полную копию"}
    end
  end

  def run("managed_retry_prune", _params, assigns) do
    case assigns.managed_snapshot_latest do
      %{instance_id: id, error: error} when not is_nil(error) and id == assigns.instance.id ->
        case ManagedSnapshots.retry_prune(id) do
          {:ok, %{error: nil}} -> {:info, "Очистка прежних копий повторена"}
          _ -> {:error, "Очистка прежних копий не завершена"}
        end

      _ ->
        {:none, nil}
    end
  end

  defp translate({:ok, _}, success, _failure), do: {:info, success}

  defp translate({:error, reason}, _success, failure),
    do: {:error, "#{failure}: #{inspect(reason)}"}

  defp snapshot_error(:busy), do: "уже выполняется другая операция"
  defp snapshot_error(:offline), do: "агент не на связи"
  defp snapshot_error(:unsupported), do: "агент не поддерживает полный слепок"
  defp snapshot_error(:storage_unavailable), do: "хранилище не настроено"
  defp snapshot_error(reason), do: inspect(reason)
end
