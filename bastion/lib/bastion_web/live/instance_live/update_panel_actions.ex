defmodule BastionWeb.InstanceLive.UpdatePanelActions do
  @moduledoc "Update requests for the selected managed instance."

  alias Bastion.ManagedUpdates

  def start(version, %{
        instance: %{transport: "node"} = instance,
        managed_latest: %{version: version} = release,
        current_admin: admin
      }) do
    case ManagedUpdates.start(instance.id, admin, nil, release) do
      {:ok, _operation} -> {:info, "Обновление поставлено в очередь"}
      {:error, reason} -> {:error, "Обновление не принято: #{inspect(reason)}"}
    end
  end

  def start(_version, _assigns),
    do: {:error, "Опубликованный релиз изменился или недоступен. Проверьте версию и повторите."}
end
