defmodule BastionWeb.InstanceLive.PanelHelpers do
  use BastionWeb, :html
  import BastionWeb.InstanceLive.Components
  alias Bastion.{Backups, Snapshots}

  def snapshot_point(snapshot) do
    case DateTime.from_iso8601(snapshot.release_compatibility["captured_at"] || "") do
      {:ok, at, _offset} -> datetime(at)
      _ -> datetime(snapshot.finished_at)
    end
  end

  def backups_supported?(instance), do: Backups.supported?(instance)
  def snapshots_supported?(instance), do: Snapshots.supported?(instance)
  def snapshot_stale?(nil), do: false

  def snapshot_stale?(snapshot),
    do: DateTime.diff(DateTime.utc_now(), snapshot.finished_at) > 86_400

  def format_size(nil), do: "—"
  def format_size(bytes) when bytes < 1_048_576, do: "#{max(div(bytes, 1024), 1)} КБ"
  def format_size(bytes), do: :erlang.float_to_binary(bytes / 1_048_576, decimals: 1) <> " МБ"

  def containers(%{status: %{"containers" => containers}}), do: containers
  def containers(_instance), do: []

  def start_needed?(%{stopped_at: stopped_at} = instance) do
    not is_nil(stopped_at) or
      Enum.any?(containers(instance), fn container ->
        container["service"] in ["server", "client"] and container["state"] != "running"
      end)
  end

  def env_supported?(instance), do: "env_write" in instance.actions

  def agent_revision(%{status: %{"agent" => %{"version" => version}}}) when is_binary(version),
    do: version

  def agent_revision(%{status: %{"agent" => %{"revision" => revision}}})
      when is_binary(revision),
      do: String.slice(revision, 0, 7)

  def agent_revision(_instance), do: "—"

  def confirmed_release(%{status: %{"rollback" => %{"current" => current}}})
      when is_map(current),
      do: current

  def confirmed_release(_), do: %{}

  def last_attempt(%{status: %{"rollback" => %{"attempt" => attempt}}})
      when is_map(attempt),
      do: attempt

  def last_attempt(_), do: %{}

  def missing_env(%{status: %{"env" => %{"missing" => missing}}}) when is_list(missing),
    do: missing

  def missing_env(_instance), do: []

  def busy?(commands), do: Enum.any?(commands, &(&1.status in ["sent", "running"]))

  def upload_error(:too_large), do: "файл больше 5 ГБ"
  def upload_error(:too_many_files), do: "можно только один файл"
  def upload_error(error), do: to_string(error)

  def operation_stage(%{progress: %{"stage" => "waiting_dns"}}), do: "Ожидаем DNS"
  def operation_stage(%{progress: %{"stage" => "dns_error"}}), do: "Ошибка DNS"
  def operation_stage(%{status: "error"}), do: "Ошибка"
  def operation_stage(%{status: "ok"}), do: "Готово"
  def operation_stage(%{status: "unknown"}), do: "Результат неизвестен"
  def operation_stage(%{status: "waiting_external"}), do: "Ожидает внешнего условия"
  def operation_stage(%{status: "pending"}), do: "В очереди"
  def operation_stage(_operation), do: "Выполняется"

  def technical_action("instance_update"), do: "Обновление Delivest"
  def technical_action("instance_move"), do: "Перенос франшизы"
  def technical_action("instance_create"), do: "Создание франшизы"
  def technical_action("domain_rollback"), do: "Откат адреса"
  def technical_action("diagnostics"), do: "Диагностика"
  def technical_action(action), do: action_label(action)

  def mobile_registry_status("current"), do: "Актуален"
  def mobile_registry_status("stale"), do: "Устарел · нужна сверка"
  def mobile_registry_status("conflict"), do: "Конфликт регистрации"
  def mobile_registry_status("source_unavailable"), do: "Источник недоступен"
  def mobile_registry_status(_), do: "Протокол пока не поддерживается"
end
