defmodule BastionWeb.InstanceLive.RolloutPanel do
  alias Bastion.ManagedRollout

  def change(attrs) do
    %{
      "scope" => if(attrs["scope"] == "selected", do: "selected", else: "all"),
      "instance_ids" => Map.get(attrs, "instance_ids", []),
      "canary_id" => Map.get(attrs, "canary_id", "")
    }
  end

  def start(assigns, attrs) do
    release = assigns.managed_release
    targets = selected_rollout_targets(assigns.managed_targets, attrs)
    target_ids = Enum.map(targets, & &1.id)

    cond do
      active_managed_rollout?(assigns.managed_rollout) ->
        {:error, :already_running}

      not match?({:ok, _}, release) ->
        {:error, :release_unavailable}

      attrs["release_preview"] != rollout_preview_id(release) ->
        {:error, :release_changed}

      attrs["scope"] == "all" and
          attrs["fleet_preview"] != rollout_preview_id(Enum.sort(target_ids)) ->
        {:error, :invalid_selection}

      attrs["scope"] == "selected" and
          Enum.sort(Enum.uniq(List.wrap(Map.get(attrs, "instance_ids", [])))) !=
            Enum.sort(target_ids) ->
        {:error, :invalid_selection}

      targets == [] ->
        {:error, :empty_selection}

      attrs["canary_id"] not in target_ids ->
        {:error, :invalid_canary}

      true ->
        {:ok, pinned} = release
        ManagedRollout.start(target_ids, attrs["canary_id"], assigns.current_admin, pinned)
    end
  end

  def active_managed_rollout?(%{status: status}), do: status in ["running", "paused"]
  def active_managed_rollout?(_), do: false

  def update_status("running"), do: "Выполняется"
  def update_status("paused"), do: "Приостановлено"
  def update_status("done"), do: "Завершено"
  def update_status("pending"), do: "В очереди"
  def update_status("ok"), do: "Обновлена"
  def update_status("error"), do: "Ошибка"
  def update_status(_), do: "Нужна проверка"

  def selected_rollout_targets(targets, %{"scope" => "all"}), do: targets

  def selected_rollout_targets(targets, %{"scope" => "selected"} = attrs) do
    ids = Map.get(attrs, "instance_ids", []) |> List.wrap() |> MapSet.new()
    Enum.filter(targets, &MapSet.member?(ids, &1.id))
  end

  def selected_rollout_targets(_, _), do: []

  def preview(assigns), do: %{release: assigns.managed_release, targets: assigns.managed_targets}

  def rollout_preview_id(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value)) |> Base.url_encode64(padding: false)
  end

  def error(:already_running), do: "Обновление уже выполняется или приостановлено."
  def error(:release_unavailable), do: "Доступный релиз не найден. Повторите позже."

  def error(:release_changed),
    do: "Доступный релиз изменился. Проверьте новую версию и повторите запуск."

  def error(:empty_selection), do: "Нет выбранных франшиз для обновления."
  def error(:invalid_canary), do: "Выберите контрольную франшизу из целей обновления."

  def error(:invalid_selection),
    do: "Состав изменился. Проверьте цели и попробуйте снова."

  def error(reason), do: "Не удалось запустить обновление: #{inspect(reason)}"
end
