defmodule Bastion.Telegram.FleetScreens do
  import Bastion.Telegram, only: [escape: 1]

  alias Bastion.{Fleet, Health, Instances, Nodes, Releases}
  alias Bastion.Telegram.Screens

  def overview do
    now = DateTime.utc_now()
    nodes = Nodes.list_nodes()
    instances = Instances.list_instances()
    online = Enum.count(nodes, &Fleet.connected?(&1, now))
    offline = length(nodes) - online

    levels = Enum.frequencies_by(instances, &franchise_level(&1, now))

    franchise_summary =
      status_counts(
        [
          ok: "в работе",
          down: "ошибок",
          offline: "без связи",
          unknown: "нет свежих данных",
          warning: "предупреждений",
          stopped: "плановая остановка",
          maintenance: "на обслуживании"
        ],
        levels
      )

    node_summary =
      status_counts([online: "на связи", offline: "без связи"], %{
        online: online,
        offline: offline
      })

    text =
      [
        "<b>Обзор</b>",
        summary_line("Ноды", length(nodes), node_summary),
        summary_line("Франшизы", length(instances), franchise_summary)
      ]
      |> Enum.join("\n")

    {text, [[{"Все франшизы", "l"}]]}
  end

  def franchise_button(instance, now) do
    light = if franchise_level(instance, now) in [:ok, :stopped, :maintenance], do: "🟢", else: "🔴"
    {"#{instance.name} #{light}", "i:" <> instance.id}
  end

  defp franchise_level(instance, now) do
    case Health.evaluate(instance, now).level do
      :ok when instance.transport == "agent" and is_nil(instance.status) -> :unknown
      level -> level
    end
  end

  defp status_counts(labels, counts) do
    for {status, label} <- labels, count = Map.get(counts, status, 0), count > 0 do
      "#{label} #{count}"
    end
  end

  defp summary_line(title, total, status_counts) do
    Enum.join(["<b>#{title}</b> · #{total}" | status_counts], " · ")
  end

  def instance(instance, notice \\ nil, version \\ :fetch, selected_operation \\ nil) do
    state = Fleet.instance(instance)

    version =
      case version do
        :fetch ->
          case Releases.Managed.next(state.placement && state.placement.observed_release) do
            {:ok, release} -> release.version
            {:error, :already_current} -> state.placement.observed_release
            _ -> nil
          end

        known ->
          known
      end

    installed = state.placement && state.placement.observed_release
    operation = selected_operation || state.operation

    checks = [
      "<b>Витрина</b> · #{Fleet.label(state.site)}",
      "<b>API</b> · #{Fleet.label(state.api)}",
      "<b>Проверено</b> · #{checked_at(instance.checked_at)}"
    ]

    details =
      [
        "<b>Сервер</b> · #{if state.connected, do: "На связи", else: "Нет связи"}",
        "<b>Delivest</b> · #{version_text(installed, version)}",
        "<b>Резервная копия</b> · #{backup_text(state)}",
        operation && "<b>Последняя операция</b> · #{operation_text(operation)}",
        notice && escape(notice)
      ]
      |> Enum.reject(&is_nil/1)

    text =
      Enum.join(
        ["<b>#{escape(instance.name)}</b>", Enum.join(checks, "\n"), Enum.join(details, "\n")],
        "\n\n"
      )

    update = if state.placement, do: "ma:" <> instance.id
    {text, Screens.card_buttons(instance, update)}
  end

  defp checked_at(nil), do: "Нет данных"

  defp checked_at(time) do
    time |> DateTime.add(3, :hour) |> Calendar.strftime("%d.%m.%Y %H:%M МСК")
  end

  defp version_text(installed, installed) when is_binary(installed),
    do: "Установлена актуальная версия #{escape(installed)}"

  defp version_text(nil, nil), do: "Нет данных о версии"
  defp version_text(installed, nil), do: "Установлена #{escape(installed)}"
  defp version_text(nil, published), do: "Доступна #{escape(published)}"

  defp version_text(installed, published),
    do: "Установлена #{escape(installed)} · доступна #{escape(published)}"

  defp backup_text(state) do
    label = if state.backup == :ok, do: "Актуальна", else: Fleet.label(state.backup)

    if state.latest_backup,
      do: "#{label} · #{checked_at(state.latest_backup.finished_at)}",
      else: label
  end

  def confirm(instance, release, token) do
    {"<b>Обновить Delivest</b>\n#{escape(instance.name)} · v#{escape(release.version)}",
     [[{"Подтвердить", "my:" <> token}, {"Назад", "i:" <> instance.id}]]}
  end

  defp operation_text(operation) do
    action =
      case operation.action do
        "status" -> "Проверка статуса"
        "start" -> "Включение"
        "stop" -> "Остановка"
        "diagnostics" -> "Диагностика"
        "backup" -> "Резервное копирование"
        "backup_database" -> "Копирование базы"
        "instance_update" -> "Обновление Delivest"
        "instance_create" -> "Создание франшизы"
        "instance_delete" -> "Удаление франшизы"
        "instance_cleanup" -> "Очистка франшизы"
        "domain_prepare" -> "Подготовка домена"
        "domain_activate" -> "Подключение домена"
        "domain_release" -> "Освобождение домена"
        "domain_rollback" -> "Откат изменений домена"
        _ -> "Действие"
      end

    status =
      case operation.status do
        "pending" -> "В очереди"
        "running" -> "Выполняется"
        "waiting_external" -> "Ожидает внешней проверки"
        "ok" -> "Успешно"
        "error" -> "Ошибка"
        _ -> "Результат уточняется"
      end

    "#{action} · #{status}"
  end
end
