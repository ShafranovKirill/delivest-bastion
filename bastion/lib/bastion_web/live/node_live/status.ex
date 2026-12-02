defmodule BastionWeb.NodeLive.Status do
  @moduledoc "Operator-facing labels for a Node's installation, connection, and checks."

  alias Bastion.Fleet

  @stages %{
    "not_started" => "Установка не начата",
    "checking_ssh" => "Проверяем SSH",
    "preflight" => "Проверяем сервер",
    "download" => "Загружаем Node",
    "packages" => "Устанавливаем зависимости",
    "release" => "Устанавливаем Node",
    "systemd" => "Запускаем службу",
    "registration" => "Регистрируем Node",
    "waiting_registration" => "Ожидаем регистрации",
    "waiting_dependencies" => "Проверяем инфраструктуру",
    "ready" => "Установка завершена",
    "error" => "Ошибка установки",
    "interrupted" => "Установка прервана"
  }

  @checks %{
    "docker" => "Docker",
    "docker_compose" => "Docker Compose",
    "nginx" => "Nginx",
    "certbot" => "Certbot",
    "dns" => "DNS",
    "router" => "HTTPS-роутер",
    "renewal" => "Продление сертификатов"
  }

  def install_label(node),
    do: Map.get(@stages, node.install_status, "Состояние установки неизвестно")

  def connection_label(node) do
    cond do
      is_nil(node.last_seen_at) -> "Ещё не подключался"
      Fleet.connected?(node) -> "На связи"
      true -> "Связь потеряна"
    end
  end

  def readiness_label(node) do
    infrastructure = node.infrastructure || %{}

    cond do
      infrastructure["ready"] == true and Fleet.connected?(node) -> "Готов к размещению"
      not Fleet.connected?(node) -> "Проверка не завершена"
      infrastructure["ready"] == false -> "Требуется настройка"
      true -> "Проверка не завершена"
    end
  end

  def check_failures(node) do
    infrastructure = node.infrastructure || %{}

    errors =
      if is_map(infrastructure["check_errors"]), do: infrastructure["check_errors"], else: %{}

    checks = if is_map(infrastructure["checks"]), do: infrastructure["checks"], else: %{}

    checks
    |> Enum.filter(fn {_name, passed} -> passed == false end)
    |> Enum.sort_by(fn {name, _} -> name end)
    |> Enum.map(fn {name, _} ->
      reason = Map.get(errors, name)
      label = Map.get(@checks, name, "Неизвестная проверка")

      case reason do
        %{"reason" => value} when is_binary(value) and value != "" ->
          "#{label}: #{safe_reason(value)}"

        value when is_binary(value) and value != "" ->
          "#{label}: #{safe_reason(value)}"

        _ ->
          "#{label}: проверка не прошла"
      end
    end)
  end

  defp safe_reason(value) do
    value
    |> String.replace(~r/[[:cntrl:]]/u, " ")
    |> String.trim()
    |> String.slice(0, 160)
  end

  def tone("Готов к размещению"), do: :success
  def tone("На связи"), do: :success
  def tone("Установка завершена"), do: :success
  def tone("Связь потеряна"), do: :error
  def tone("Требуется настройка"), do: :warning
  def tone("Ошибка установки"), do: :error
  def tone(_), do: :muted
end
