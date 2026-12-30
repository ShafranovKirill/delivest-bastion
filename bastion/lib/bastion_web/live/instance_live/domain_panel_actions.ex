defmodule BastionWeb.InstanceLive.DomainPanelActions do
  @moduledoc "Domain panel commands scoped to the currently selected instance."

  alias Bastion.{Domains, ManagedInstances}

  def run(
        action,
        binding_id,
        %{instance: %{transport: "node"}, domain_bindings: bindings} = assigns
      ) do
    if Enum.any?(bindings, &(&1.id == binding_id)) do
      perform(action, binding_id, assigns.current_admin)
    else
      {:error, "Адрес не принадлежит франшизе", false}
    end
  end

  def run(_action, _binding_id, _assigns),
    do: {:error, "Адрес не принадлежит франшизе", false}

  defp perform("managed_release_domain", id, admin),
    do:
      translate(
        Domains.request_release(id, admin),
        "Освобождение адреса запущено",
        "Адрес не освобождён"
      )

  defp perform("managed_prepare_domain", id, admin) do
    case Domains.request_prepare(id, nil, admin) do
      {:ok, _} -> {:info, "Подготовка нового адреса запущена", true}
      {:error, :waiting_dns} -> {:info, "Ожидаем DNS", true}
      {:error, reason} -> {:error, "Адрес не готов: #{inspect(reason)}", true}
    end
  end

  defp perform("managed_confirm_browser", id, admin),
    do:
      translate(
        ManagedInstances.confirm_browser(id, admin),
        "Проверка браузером записана",
        "Проверка не принята"
      )

  defp perform("managed_activate_domain", id, admin),
    do:
      translate(
        ManagedInstances.activate(id, admin),
        "Переключение запущено",
        "Переключение невозможно"
      )

  defp translate({:ok, _}, success, _failure), do: {:info, success, true}

  defp translate({:error, reason}, _success, failure),
    do: {:error, "#{failure}: #{inspect(reason)}", true}
end
