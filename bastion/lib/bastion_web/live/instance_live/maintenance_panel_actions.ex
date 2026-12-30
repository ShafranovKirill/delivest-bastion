defmodule BastionWeb.InstanceLive.MaintenancePanelActions do
  @moduledoc "Maintenance commands for the selected instance."

  alias Bastion.Maintenance

  def run("maintenance_start", %{"minutes" => value}, instance) do
    minutes =
      case Integer.parse(value) do
        {number, ""} -> number
        _ -> nil
      end

    case Maintenance.start(instance, minutes) do
      {:ok, updated} -> {:info, "Обслуживание включено", updated}
      {:error, _} -> {:error, "Не удалось включить обслуживание", nil}
    end
  end

  def run("maintenance_finish", _params, instance) do
    case Maintenance.finish(instance) do
      {:ok, updated} -> {:info, "Обслуживание завершено", updated}
      {:error, _} -> {:error, "Не удалось завершить обслуживание", nil}
    end
  end
end
