defmodule BastionWeb.InstanceLive.Show do
  use BastionWeb, :live_view

  import BastionWeb.InstanceLive.Components
  import BastionWeb.InstanceLive.LoadChart
  import BastionWeb.InstanceLive.OverviewComponents, only: [site_state: 1, version_cell: 1]
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  alias Bastion.{
    Backups,
    CrmAlerts,
    Downtime,
    Fleet,
    FranchiseOverview,
    Health,
    Instances,
    Maintenance,
    Metrics,
    Releases,
    SiteAlerts,
    Snapshots,
    Versions,
    ManagedCatalog,
    ManagedSnapshots,
    Nodes,
    ManagedInstances,
    ManagedUpdates,
    Domains,
    MobileRegistry
  }

  alias BastionWeb.Presence
  alias BastionWeb.InstanceLive.EnvironmentPanelState

  @tick :timer.seconds(15)
  @tabs [
    {"client", "Клиент"},
    {"state", "Мониторинг"},
    {"errors", "Проблемы"},
    {"updates", "Обновления"},
    {"logs", "Логи"},
    {"backups", "Бэкапы"},
    {"history", "История"},
    {"settings", "Настройки"}
  ]
  @node_tabs Enum.reject(@tabs, &(elem(&1, 0) in ["logs", "history"])) ++
               [{"placement", "Размещение"}, {"history", "История"}]
  @max_dump_size 5 * 1024 * 1024 * 1024

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Instances.get_instance(id) do
      nil ->
        {:ok,
         socket |> put_flash(:error, "Экземпляр не найден") |> push_navigate(to: ~p"/instances")}

      instance ->
        if connected?(socket) do
          Instances.subscribe()
          Nodes.subscribe()
          Nodes.subscribe_operation_updates()
          Phoenix.PubSub.subscribe(Bastion.PubSub, Presence.topic())
          :timer.send_interval(@tick, :tick)
        end

        {:ok,
         socket
         |> assign(
           page_title: instance.name,
           logs_form: to_form(%{"service" => "", "tail" => "200"}),
           environment: EnvironmentPanelState.new(),
           maintenance_form: to_form(%{"minutes" => "30"}),
           release_form: to_form(%{}, as: :release),
           rename_form: to_form(%{"name" => instance.name}, as: :instance),
           dump_form: to_form(%{}),
           detail: nil,
           selected_operation: nil,
           delete_form: to_form(%{"confirm_instance_id" => ""}, as: :delete),
           restore_check_form: to_form(%{"evidence" => ""}, as: :restore_check),
           agent_release_form: to_form(%{}, as: :agent_release),
           latest_release: nil,
           latest_loading?: false,
           latest_error?: false,
           maintenance_open?: false,
           metrics_period: :day,
           client_form:
             to_form(Bastion.Instances.Instance.client_changeset(instance, %{}), as: :client),
           editing_client?: false,
           revealed_password: nil,
           tab: "client",
           search: "",
           load: nil,
           load_series: nil
         )
         |> allow_upload(:dump, accept: :any, max_entries: 1, max_file_size: @max_dump_size)
         |> assign_instance(instance)
         |> load_commands()
         |> load_backups()
         |> maybe_fetch_managed_latest()}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tabs = tabs_for(socket.assigns.instance)

    requested =
      if socket.assigns.live_action == :show,
        do: params["tab"],
        else: Atom.to_string(socket.assigns.live_action)

    tab =
      cond do
        Enum.any?(tabs, &(elem(&1, 0) == requested)) -> requested
        requested == "logs" and socket.assigns.instance.transport == "node" -> "history"
        true -> "client"
      end

    socket =
      if socket.assigns.tab != tab do
        assign(socket,
          revealed_password: nil,
          editing_client?: false,
          detail: nil
        )
      else
        socket
      end

    search = if is_binary(params["q"]), do: params["q"], else: ""
    journal_result? = tab == "history" and is_binary(params["operation"])

    socket =
      cond do
        journal_result? -> assign(socket, :detail, params["operation"])
        socket.assigns[:journal_result?] -> assign(socket, :detail, nil)
        true -> socket
      end

    socket = assign(socket, tab: tab, search: search, journal_result?: journal_result?)

    socket =
      if socket.assigns.instance.transport != "node" and tab in ["updates", "settings"] and
           is_nil(socket.assigns.latest_release) and !socket.assigns.latest_loading? and
           !socket.assigns.latest_error? do
        fetch_latest(socket)
      else
        socket
      end

    {:noreply, socket |> load_detail() |> load_metrics()}
  end

  defp tabs_for(%{transport: "node"}), do: @node_tabs
  defp tabs_for(_instance), do: @tabs

  defp tab_path(id, tab, search) do
    params = %{}
    params = if search == "", do: params, else: Map.put(params, :q, search)

    case tab do
      "client" -> ~p"/instances/#{id}/client?#{params}"
      "state" -> ~p"/instances/#{id}/state?#{params}"
      "errors" -> ~p"/instances/#{id}/errors?#{params}"
      "updates" -> ~p"/instances/#{id}/updates?#{params}"
      "logs" -> ~p"/instances/#{id}/logs?#{params}"
      "backups" -> ~p"/instances/#{id}/backups?#{params}"
      "history" -> ~p"/instances/#{id}/history?#{params}"
      "settings" -> ~p"/instances/#{id}/settings?#{params}"
      "placement" -> ~p"/instances/#{id}/placement?#{params}"
    end
  end

  defp list_path(""), do: ~p"/instances"
  defp list_path(search), do: ~p"/instances?#{%{q: search}}"

  @impl true
  def handle_event("open_technical_detail", %{"id" => id}, socket) do
    {:noreply, socket |> assign(:detail, id) |> load_detail()}
  end

  def handle_event("close_technical_detail", _, socket) do
    socket = assign(socket, detail: nil, selected_operation: nil)

    socket =
      if socket.assigns.tab == "history" and socket.assigns.journal_result? do
        socket
        |> assign(:journal_result?, false)
        |> push_patch(
          to: tab_path(socket.assigns.instance.id, "history", socket.assigns.search),
          replace: true
        )
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_event("close_env", _, socket),
    do: {:noreply, update(socket, :environment, &EnvironmentPanelState.close/1)}

  def handle_event("mobile_registry_reconcile", _params, socket) do
    case Nodes.request_mobile_registry(socket.assigns.instance.id) do
      :ok -> {:noreply, put_flash(socket, :info, "Запрошена сверка мобильного реестра")}
      _ -> {:noreply, put_flash(socket, :error, "Нет активного размещения")}
    end
  end

  @impl true
  def handle_event("edit_client", _params, socket) do
    {:noreply,
     assign(socket,
       editing_client?: true,
       revealed_password: nil,
       client_form:
         to_form(Bastion.Instances.Instance.client_changeset(socket.assigns.instance, %{}),
           as: :client
         )
     )}
  end

  def handle_event("cancel_client", _params, socket) do
    {:noreply,
     assign(socket,
       editing_client?: false,
       revealed_password: nil,
       client_form:
         to_form(Bastion.Instances.Instance.client_changeset(socket.assigns.instance, %{}),
           as: :client
         )
     )}
  end

  def handle_event("save_client", _, %{assigns: %{editing_client?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("save_client", %{"client" => attrs}, socket) do
    case Instances.update_client(socket.assigns.instance, attrs) do
      {:ok, instance} ->
        {:noreply,
         socket
         |> assign_instance(instance)
         |> assign(
           editing_client?: false,
           revealed_password: nil,
           client_form:
             to_form(Bastion.Instances.Instance.client_changeset(instance, %{}), as: :client)
         )
         |> put_flash(:info, "Данные сохранены")}

      {:error, changeset} ->
        changeset = Ecto.Changeset.delete_change(changeset, :admin_password)
        {:noreply, assign(socket, client_form: to_form(changeset, as: :client))}
    end
  end

  def handle_event("reveal_password", _params, socket) do
    case Bastion.Credentials.decrypt(socket.assigns.instance.admin_password_encrypted) do
      {:ok, password} ->
        {:noreply, assign(socket, revealed_password: password)}

      {:error, _} ->
        {:noreply,
         put_flash(socket, :error, "Не удалось расшифровать пароль. Сохраните его заново.")}
    end
  end

  def handle_event("hide_password", _params, socket),
    do: {:noreply, assign(socket, revealed_password: nil)}

  def handle_event("install_release", _params, socket) do
    socket =
      case if(socket.assigns.latest_loading?, do: nil, else: socket.assigns.latest_release) do
        nil ->
          {:error, :release_unavailable}

        bundle ->
          Bastion.Updates.update(
            socket.assigns.instance,
            bundle.version,
            socket.assigns.current_admin
          )
      end
      |> case do
        {:ok, command} ->
          show_logs(socket, command)

        {:error, :offline} ->
          put_flash(socket, :error, "Агент не на связи")

        {:error, :agent_upgrade_required} ->
          put_flash(socket, :error, "Сначала обновите агент")

        {:error, :invalid_version} ->
          put_flash(socket, :error, "Неверный формат версии")

        {:error, :already_current} ->
          put_flash(socket, :info, "Уже установлена эта или более новая версия")

        {:error, reason} ->
          put_flash(socket, :error, release_error(reason))
      end

    {:noreply, socket}
  end

  def handle_event("install_agent_release", _params, socket) do
    socket =
      case if(socket.assigns.latest_loading?, do: nil, else: socket.assigns.latest_release) do
        nil ->
          put_flash(socket, :error, "Не удалось получить последний релиз")

        bundle ->
          current =
            get_in(socket.assigns.instance.status || %{}, ["agent", "version"]) ||
              socket.assigns.instance.agent_version

          if Releases.newer?(bundle.version, current),
            do:
              send_command(socket, "agent_update", %{"release" => bundle.manifest}, &show_logs/2),
            else: put_flash(socket, :info, "Агент уже актуален")
      end

    {:noreply, socket}
  end

  def handle_event("refresh_latest", _, %{assigns: %{instance: %{transport: "node"}}} = socket),
    do: {:noreply, maybe_fetch_managed_latest(socket)}

  def handle_event("refresh_latest", _params, socket), do: {:noreply, fetch_latest(socket)}

  def handle_event("managed_update", %{"version" => version}, socket) do
    instance = socket.assigns.instance

    case {instance.transport, socket.assigns.managed_latest} do
      {"node", %{version: ^version} = release} ->
        case ManagedUpdates.start(instance.id, socket.assigns.current_admin, nil, release) do
          {:ok, _operation} ->
            {:noreply,
             socket
             |> assign_instance(instance)
             |> put_flash(:info, "Обновление поставлено в очередь")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Обновление не принято: #{inspect(reason)}")}
        end

      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Опубликованный релиз изменился или недоступен. Проверьте версию и повторите."
         )}
    end
  end

  def handle_event("managed_command", %{"action" => action}, socket) do
    case Nodes.queue(socket.assigns.instance.id, action, socket.assigns.current_admin) do
      {:ok, _operation} ->
        {:noreply,
         socket
         |> assign_instance(socket.assigns.instance)
         |> put_flash(:info, "Команда поставлена в очередь")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Команда не принята: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_release_domain", %{"binding-id" => id}, socket) do
    if Enum.any?(socket.assigns.domain_bindings, &(&1.id == id)) do
      case Domains.request_release(id, socket.assigns.current_admin) do
        {:ok, _} ->
          {:noreply, socket |> reload() |> put_flash(:info, "Освобождение адреса запущено")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Адрес не освобождён: #{inspect(reason)}")}
      end
    else
      {:noreply, put_flash(socket, :error, "Адрес не принадлежит франшизе")}
    end
  end

  def handle_event("managed_delete", %{"delete" => %{"confirm_instance_id" => id}}, socket) do
    if id == socket.assigns.instance.id do
      case Nodes.queue(id, "instance_delete", socket.assigns.current_admin, %{
             "confirm_instance_id" => id
           }) do
        {:ok, _} ->
          {:noreply, socket |> reload() |> put_flash(:info, "Удаление установки запущено")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Удаление не запущено: #{inspect(reason)}")}
      end
    else
      {:noreply, put_flash(socket, :error, "Укажите точный ID франшизы")}
    end
  end

  def handle_event("managed_retry_create", _, socket) do
    case ManagedInstances.retry_create(socket.assigns.instance.id) do
      {:ok, _} ->
        {:noreply,
         socket |> reload() |> put_flash(:info, "Повтор создания запущен с прежним ID и релизом")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Повтор невозможен: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_cancel_create", _, socket) do
    case ManagedInstances.cancel_create(
           socket.assigns.instance.id,
           socket.assigns.current_admin
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> reload()
         |> put_flash(
           :info,
           "Заявка отменена до отправки команды агенту. Франшиза и DNS-записи сохранены"
         )}

      {:error, _reason} ->
        {:noreply,
         socket
         |> reload()
         |> put_flash(:error, "Заявку уже нельзя отменить. Карточка обновлена")}
    end
  end

  def handle_event("managed_cleanup", _, socket) do
    case ManagedInstances.request_cleanup(
           socket.assigns.instance.id,
           socket.assigns.current_admin
         ) do
      {:ok, _} ->
        {:noreply,
         socket
         |> reload()
         |> put_flash(:info, "Очистка неудачной установки запущена; данные сохранены")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Очистка невозможна: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_prepare_domain", %{"binding-id" => id}, socket) do
    case Domains.request_prepare(id, nil, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Подготовка нового адреса запущена")}

      {:error, :waiting_dns} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Ожидаем DNS")}

      {:error, reason} ->
        {:noreply, socket |> reload() |> put_flash(:error, "Адрес не готов: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_confirm_browser", %{"binding-id" => id}, socket) do
    case ManagedInstances.confirm_browser(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Проверка браузером записана")}

      {:error, reason} ->
        {:noreply,
         socket |> reload() |> put_flash(:error, "Проверка не принята: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_activate_domain", %{"binding-id" => id}, socket) do
    case ManagedInstances.activate(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Переключение запущено")}

      {:error, reason} ->
        {:noreply,
         socket |> reload() |> put_flash(:error, "Переключение невозможно: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_retry_rollback", _, socket) do
    case ManagedInstances.retry_rollback(
           socket.assigns.instance.id,
           socket.assigns.current_admin
         ) do
      {:ok, _} ->
        {:noreply, socket |> reload() |> put_flash(:info, "Повтор отката запущен")}

      {:error, reason} ->
        {:noreply,
         socket |> reload() |> put_flash(:error, "Повтор отката невозможен: #{inspect(reason)}")}
    end
  end

  def handle_event("change_managed_name", %{"instance" => attrs}, socket),
    do: {:noreply, assign(socket, :rename_form, to_form(attrs, as: :instance))}

  def handle_event("rename_managed", %{"instance" => %{"name" => name}}, socket) do
    socket = assign(socket, :rename_form, to_form(%{"name" => name}, as: :instance))

    case Nodes.rename_instance(socket.assigns.instance.id, name) do
      {:ok, instance} ->
        {:noreply, socket |> assign_instance(instance) |> put_flash(:info, "Название сохранено")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Не удалось сохранить название")}
    end
  end

  def handle_event("command", %{"action" => "agent_update"}, socket) do
    if "release_manifest_v1" in socket.assigns.instance.capabilities do
      handle_event("install_agent_release", %{}, socket)
    else
      {:noreply, send_command(socket, "agent_update", %{}, &show_logs/2)}
    end
  end

  def handle_event("command", %{"action" => action}, socket) do
    {:noreply, send_command(socket, action, %{}, &show_logs/2)}
  end

  def handle_event("logs", %{"service" => service, "tail" => tail}, socket) do
    socket = assign(socket, logs_form: to_form(%{"service" => service, "tail" => tail}))

    {:noreply,
     send_command(socket, "logs", %{"service" => service, "tail" => tail}, &show_logs/2)}
  end

  def handle_event("crm_dismiss", %{"id" => order_id}, socket) do
    case CrmAlerts.dismiss(socket.assigns.instance, order_id) do
      {:ok, instance} ->
        {:noreply, assign_instance(socket, instance)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Не удалось убрать оповещение")}
    end
  end

  def handle_event("validate_dump", _params, socket), do: {:noreply, socket}

  def handle_event("restore_file", _params, socket) do
    %{instance: instance, current_admin: admin} = socket.assigns

    results =
      consume_uploaded_entries(socket, :dump, fn %{path: path}, entry ->
        {:ok, Backups.import_file(instance, path, "#{admin} · #{entry.client_name}")}
      end)

    socket =
      case results do
        [{:ok, backup}] -> restore_backup(socket, backup)
        [{:error, reason}] -> put_flash(socket, :error, "Файл не принят: #{reason}")
        [] -> put_flash(socket, :error, "Выберите файл дампа")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event("env_load", _params, %{assigns: %{environment: %{loaded?: true}}} = socket),
    do: {:noreply, update(socket, :environment, &EnvironmentPanelState.open/1)}

  def handle_event("env_load", _params, socket), do: handle_event("env_reload", %{}, socket)

  def handle_event("env_reload", _params, socket) do
    {:noreply,
     send_command(socket, "env_read", %{}, fn socket, command ->
       update(socket, :environment, &EnvironmentPanelState.request(&1, command.id))
     end)}
  end

  def handle_event(
        "recover_env",
        %{"env_open" => "true", "content" => content},
        %{assigns: %{tab: "settings", instance: %{transport: "agent"}}} = socket
      ) do
    {:noreply, update(socket, :environment, &EnvironmentPanelState.recover(&1, content))}
  end

  def handle_event("recover_env", _, socket), do: {:noreply, socket}

  def handle_event("env_change", %{"content" => content}, socket),
    do: {:noreply, update(socket, :environment, &EnvironmentPanelState.change(&1, content))}

  def handle_event("env_save", %{"content" => content}, socket) do
    socket = update(socket, :environment, &EnvironmentPanelState.change(&1, content))

    {:noreply,
     send_command(socket, "env_write", %{"content" => content}, fn socket, _command ->
       put_flash(socket, :info, ".env отправлен агенту, сервисы будут пересозданы")
     end)}
  end

  def handle_event("metrics_period", %{"period" => period}, socket) do
    period = Enum.find(Metrics.periods(), :day, &(to_string(&1) == period))
    {:noreply, socket |> assign(metrics_period: period) |> load_metrics()}
  end

  def handle_event("backup", _params, socket) do
    socket =
      case Backups.start(socket.assigns.instance, socket.assigns.current_admin) do
        {:ok, _backup} -> put_flash(socket, :info, "Агент делает бэкап")
        {:error, reason} -> put_flash(socket, :error, "Бэкап не начат: #{reason}")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event("full_snapshot", _params, socket) do
    socket =
      case Snapshots.start(socket.assigns.instance, socket.assigns.current_admin) do
        {:ok, _snapshot} ->
          put_flash(socket, :info, "Агент создаёт полный слепок")

        {:error, reason} ->
          put_flash(socket, :error, "Слепок не начат: #{snapshot_error(reason)}")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event("managed_snapshot", _, socket) do
    socket =
      case ManagedSnapshots.start(socket.assigns.instance, socket.assigns.current_admin) do
        {:ok, _} -> put_flash(socket, :info, "Нода создаёт полную копию")
        {:error, reason} -> put_flash(socket, :error, "Копия не начата: #{inspect(reason)}")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event("managed_database_backup", _, socket) do
    socket =
      case ManagedSnapshots.start_database(socket.assigns.instance, socket.assigns.current_admin) do
        {:ok, _} -> put_flash(socket, :info, "Нода создаёт дамп PostgreSQL")
        {:error, :not_running} -> put_flash(socket, :error, "Сначала запустите франшизу")
        {:error, reason} -> put_flash(socket, :error, "Дамп не начат: #{inspect(reason)}")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event(
        "managed_restore_checked",
        %{"snapshot_id" => id, "restore_check" => %{"evidence" => evidence}},
        socket
      ) do
    if socket.assigns.instance.transport == "node" and socket.assigns.managed_snapshot_latest &&
         socket.assigns.managed_snapshot_latest.id == id do
      case ManagedSnapshots.confirm_restore(id, socket.assigns.current_admin, evidence) do
        {:ok, _} ->
          {:noreply,
           socket |> load_backups() |> put_flash(:info, "Проверка восстановления записана")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Проверка не записана: #{inspect(reason)}")}
      end
    else
      {:noreply, put_flash(socket, :error, "Выберите текущую полную копию")}
    end
  end

  def handle_event("managed_retry_prune", _, socket) do
    case socket.assigns.managed_snapshot_latest do
      %{instance_id: instance_id, error: error} when not is_nil(error) ->
        case ManagedSnapshots.retry_prune(instance_id) do
          {:ok, %{error: nil}} ->
            {:noreply,
             socket |> load_backups() |> put_flash(:info, "Очистка прежних копий повторена")}

          _ ->
            {:noreply,
             socket |> load_backups() |> put_flash(:error, "Очистка прежних копий не завершена")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("maintenance_toggle", _params, socket),
    do: {:noreply, assign(socket, maintenance_open?: !socket.assigns.maintenance_open?)}

  def handle_event("maintenance_start", %{"minutes" => value}, socket) do
    minutes =
      case Integer.parse(value) do
        {number, ""} -> number
        _ -> nil
      end

    socket =
      case Maintenance.start(socket.assigns.instance, minutes) do
        {:ok, instance} ->
          socket
          |> assign_instance(instance)
          |> assign(maintenance_open?: false)
          |> put_flash(:info, "Обслуживание включено")

        {:error, _reason} ->
          put_flash(socket, :error, "Не удалось включить обслуживание")
      end

    {:noreply, socket}
  end

  def handle_event("maintenance_finish", _params, socket) do
    socket =
      case Maintenance.finish(socket.assigns.instance) do
        {:ok, instance} ->
          socket |> assign_instance(instance) |> put_flash(:info, "Обслуживание завершено")

        {:error, _reason} ->
          put_flash(socket, :error, "Не удалось завершить обслуживание")
      end

    {:noreply, socket}
  end

  def handle_event("restore", %{"backup_id" => backup_id}, socket) do
    socket =
      case Backups.get(backup_id) do
        %{status: "ok", instance_id: id} = backup when id == socket.assigns.instance.id ->
          restore_backup(socket, backup)

        _ ->
          put_flash(socket, :error, "Бэкап не найден")
      end

    {:noreply, socket}
  end

  def handle_event("delete", _params, %{assigns: %{instance: %{transport: "node"}}} = socket) do
    {:noreply,
     put_flash(socket, :error, "Удаление управляемой франшизы требует отдельной операции")}
  end

  def handle_event("delete", _params, socket) do
    {:ok, _} = Instances.delete_instance(socket.assigns.instance)

    {:noreply,
     socket |> put_flash(:info, "Экземпляр удалён") |> push_navigate(to: ~p"/instances")}
  end

  @impl true
  def handle_async(:latest_release, {:ok, {:ok, bundle}}, socket),
    do:
      {:noreply,
       assign(socket, latest_release: bundle, latest_loading?: false, latest_error?: false)}

  def handle_async(:latest_release, _result, socket),
    do:
      {:noreply, assign(socket, latest_release: nil, latest_loading?: false, latest_error?: true)}

  def handle_async(:managed_latest, {:ok, {:ok, release}}, socket),
    do: {:noreply, assign(socket, managed_latest: release, managed_release_state: :ready)}

  def handle_async(:managed_latest, {:ok, {:error, :already_current}}, socket),
    do: {:noreply, assign(socket, managed_latest: nil, managed_release_state: :current)}

  def handle_async(:managed_latest, {:ok, {:error, :no_upgrade_path}}, socket),
    do: {:noreply, assign(socket, managed_latest: nil, managed_release_state: :no_upgrade_path)}

  def handle_async(:managed_latest, _result, socket),
    do: {:noreply, assign(socket, managed_latest: nil, managed_release_state: :error)}

  defp maybe_fetch_managed_latest(socket) do
    socket = assign(socket, managed_latest: nil, managed_release_state: :loading)

    case socket.assigns.node_placement do
      %{observed_release: version} when is_binary(version) ->
        if connected?(socket),
          do: start_async(socket, :managed_latest, fn -> Releases.Managed.next(version) end),
          else: socket

      _ ->
        assign(socket, managed_release_state: :unreported)
    end
  end

  defp fetch_latest(socket) do
    if connected?(socket) do
      socket
      |> assign(latest_release: nil, latest_loading?: true, latest_error?: false)
      |> start_async(:latest_release, fn -> Releases.latest() end)
    else
      socket
    end
  end

  @impl true
  def handle_info({:instance_updated, %{id: id}}, %{assigns: %{instance: %{id: id}}} = socket),
    do: {:noreply, reload(socket)}

  def handle_info({:instance_deleted, %{id: id}}, %{assigns: %{instance: %{id: id}}} = socket),
    do: {:noreply, push_navigate(socket, to: ~p"/instances")}

  def handle_info(
        {:command_updated, %{instance_id: id} = command},
        %{assigns: %{instance: %{id: id}}} = socket
      ) do
    socket =
      if command.id == socket.assigns.environment.request_id and command.status == "error",
        do:
          socket
          |> update(:environment, &EnvironmentPanelState.failed/1)
          |> put_flash(:error, "Не удалось загрузить .env"),
        else: socket

    {:noreply,
     socket
     |> load_commands()
     |> assign(last_update_command: Instances.last_update_command(id))
     |> load_detail()}
  end

  def handle_info({:backup_updated, _backup}, socket), do: {:noreply, load_backups(socket)}
  def handle_info({:snapshot_updated, _snapshot}, socket), do: {:noreply, load_backups(socket)}
  def handle_info(:nodes_updated, socket), do: {:noreply, reload(socket)}

  def handle_info(
        {:node_operation_updated, %{instance_id: id}},
        %{assigns: %{instance: %{id: id}}} = socket
      ),
      do: {:noreply, reload(socket)}

  def handle_info(
        {:env_loaded, %{id: id}, content},
        %{assigns: %{environment: %{request_id: id}}} = socket
      ) do
    {:noreply, update(socket, :environment, &EnvironmentPanelState.loaded(&1, content))}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do: {:noreply, reload(socket)}

  def handle_info(:tick, socket), do: {:noreply, socket |> reload() |> load_metrics()}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp restore_backup(socket, backup) do
    case Backups.restore(socket.assigns.instance, backup, socket.assigns.current_admin) do
      {:ok, _command} ->
        socket
        |> put_flash(:info, "Агент восстанавливает базу из бэкапа")
        |> show_logs(nil)

      {:error, :offline} ->
        put_flash(socket, :error, "Агент не на связи")

      {:error, :unsupported} ->
        put_flash(socket, :error, "Агент не умеет восстанавливать, обновите экземпляр")
    end
  end

  defp show_logs(socket, command) do
    socket = if command && command.action == "logs", do: load_commands(socket), else: socket

    if socket.assigns.tab == "logs" do
      if command && command.action == "logs",
        do: assign(socket, :detail, command.id),
        else: socket
    else
      push_patch(socket, to: tab_path(socket.assigns.instance.id, "logs", socket.assigns.search))
    end
  end

  defp send_command(socket, action, args, on_sent) do
    case Instances.send_command(
           socket.assigns.instance,
           action,
           args,
           socket.assigns.current_admin
         ) do
      {:ok, command} -> on_sent.(socket, command)
      {:error, :offline} -> put_flash(socket, :error, "Агент не на связи")
      {:error, :unknown_action} -> put_flash(socket, :error, "Неизвестная команда")
    end
  end

  defp reload(socket) do
    case Instances.get_instance(socket.assigns.instance.id) do
      nil ->
        push_navigate(socket, to: ~p"/instances")

      instance ->
        previous = socket.assigns.node_placement
        socket = socket |> assign_instance(instance) |> load_detail()

        if placement_release(previous) != placement_release(socket.assigns.node_placement),
          do: maybe_fetch_managed_latest(socket),
          else: socket
    end
  end

  defp placement_release(nil), do: nil
  defp placement_release(placement), do: placement.observed_release

  defp load_detail(%{assigns: %{detail: nil}} = socket),
    do: assign(socket, :selected_operation, nil)

  defp load_detail(socket) do
    %{instance: instance, detail: id} = socket.assigns

    operation =
      case instance.transport do
        "node" -> Nodes.find_operation_for_instance(instance.id, id)
        _ -> Instances.get_command(instance.id, id)
      end

    assign(socket, :selected_operation, operation)
  end

  defp assign_instance(socket, instance) do
    now = DateTime.utc_now()
    placement = Nodes.placement_for(instance.id)
    version = Versions.instance_version(instance, placement, ManagedCatalog.latest())

    assign(socket,
      measurement_time: now,
      instance: instance,
      page_title: instance.name,
      franchise: FranchiseOverview.row(instance, placement, version, now),
      health: Health.evaluate(instance, now),
      api_state: Fleet.public_state(instance, "api", now),
      uptime: Downtime.summary(instance),
      incidents: Downtime.list_incidents(instance.id),
      operations: Instances.last_successful_operations(instance.id),
      last_update_command: Instances.last_update_command(instance.id),
      maintenance_windows: Maintenance.windows(instance),
      node_placement: placement,
      node_resources: placement && Fleet.node_resources(placement.node, now),
      mobile_registry: MobileRegistry.get(instance.id),
      node_operations: Nodes.operations_for(instance.id),
      domain_bindings:
        if(instance.transport == "node", do: ManagedInstances.bindings(instance.id), else: [])
    )
  end

  defp load_backups(socket) do
    id = socket.assigns.instance.id

    assign(socket,
      backups: Backups.list(id),
      snapshot_latest: Snapshots.latest(id),
      snapshot_current: Snapshots.current(id),
      managed_snapshot_latest: ManagedSnapshots.latest(id),
      managed_last_drill: ManagedSnapshots.last_drill(id),
      managed_snapshot_current: ManagedSnapshots.current(id),
      managed_snapshot_restore_checked: ManagedSnapshots.last_restore_checked(id),
      managed_database_latest: ManagedSnapshots.latest(id, "postgres"),
      managed_database_current: ManagedSnapshots.current(id, "postgres")
    )
  end

  defp load_metrics(%{assigns: %{tab: "state", instance: %{transport: transport}}} = socket)
       when transport != "node" do
    id = socket.assigns.instance.id

    assign(socket,
      load: Metrics.latest(id),
      load_series: Metrics.series(id, socket.assigns.metrics_period)
    )
  end

  defp load_metrics(socket), do: socket

  defp since_label(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _offset} -> datetime(at)
      _ -> iso
    end
  end

  defp since_label(_), do: nil

  defp gigabytes(kb), do: :erlang.float_to_binary(kb / 1_048_576, decimals: 1) <> " ГБ"

  defp snapshot_error(:busy), do: "уже выполняется другая операция"
  defp snapshot_error(:offline), do: "агент не на связи"
  defp snapshot_error(:unsupported), do: "агент не поддерживает полный слепок"
  defp snapshot_error(:storage_unavailable), do: "хранилище не настроено"
  defp snapshot_error(reason), do: inspect(reason)
  defp format_size(nil), do: "—"
  defp format_size(bytes) when bytes < 1_048_576, do: "#{max(div(bytes, 1024), 1)} КБ"
  defp format_size(bytes), do: :erlang.float_to_binary(bytes / 1_048_576, decimals: 1) <> " МБ"

  defp load_commands(socket),
    do: assign(socket, commands: Instances.list_commands(socket.assigns.instance.id))

  defp containers(%{status: %{"containers" => containers}}), do: containers
  defp containers(_instance), do: []

  defp services(instance),
    do: instance |> containers() |> Enum.map(& &1["service"]) |> Enum.filter(&is_binary/1)

  defp agent_revision(%{status: %{"agent" => %{"version" => version}}}) when is_binary(version),
    do: version

  defp agent_revision(%{status: %{"agent" => %{"revision" => revision}}})
       when is_binary(revision),
       do: String.slice(revision, 0, 7)

  defp agent_revision(_instance), do: "—"

  defp release_error(:release_required), do: "Выберите опубликованную версию"
  defp release_error(:missing_manifest), do: "У релиза нет release-manifest.json"
  defp release_error(:invalid_manifest), do: "Манифест релиза неполон или повреждён"
  defp release_error(:agent_upgrade_required), do: "Сначала обновите агент"
  defp release_error(:invalid_version), do: "Неверный формат версии"
  defp release_error(_), do: "Не удалось получить опубликованный релиз"

  defp app_stats?(%{status: %{} = status}),
    do: is_map(status["orders"]) or is_map(status["errors"]) or is_map(status["database"])

  defp app_stats?(_instance), do: false

  defp latest_errors(%{status: %{"errors" => %{"latest" => latest}}}) when is_list(latest),
    do: latest

  defp latest_errors(_instance), do: []

  defp database_size(%{status: %{"database" => %{"size_bytes" => bytes}}}) when is_integer(bytes),
    do: format_size(bytes)

  defp database_size(_instance), do: "—"

  defp free_disk(%{status: %{"disk" => %{"free_kb" => free}}}) when is_integer(free),
    do: gigabytes(free)

  defp free_disk(_instance), do: "—"

  defp error_time(at) when is_binary(at) do
    case NaiveDateTime.from_iso8601(at) do
      {:ok, at} ->
        at |> DateTime.from_naive!("Etc/UTC") |> DateTime.truncate(:second) |> datetime()

      _ ->
        at
    end
  end

  defp error_time(_at), do: ""

  defp site_alert_icon("orders"), do: "shopping-cart"
  defp site_alert_icon("errors"), do: "bug"
  defp site_alert_icon("disk"), do: "database"
  defp site_alert_icon(_key), do: "triangle-alert"

  defp busy?(commands), do: Enum.any?(commands, &(&1.status in ["sent", "running"]))

  defp errors_count(%{transport: "node"}, health), do: length(health.problems)

  defp errors_count(instance, health),
    do:
      length(CrmAlerts.problems(instance)) + length(health.problems) +
        map_size(instance.load_alerts) + map_size(instance.site_alerts) +
        length(latest_errors(instance))

  defp operation_time(nil), do: nil

  defp operation_time(command),
    do: command.finished_at || command.started_at || command.inserted_at

  defp operation_label(nil), do: "Нет записей в Bastion"
  defp operation_label(command), do: datetime(operation_time(command))

  defp working_operation(operations) do
    Enum.find(operations, &(&1.status in ~w(pending running waiting_external))) ||
      case Enum.find(operations, &(&1.action == "instance_create")) do
        %{status: "error", progress: progress} = operation ->
          if progress["stage"] != "cancelled", do: operation

        _ ->
          nil
      end
  end

  defp operation_tab("instance_create"), do: "placement"
  defp operation_tab("instance_move"), do: "placement"
  defp operation_tab("instance_update"), do: "updates"
  defp operation_tab("domain_rollback"), do: "settings"
  defp operation_tab(_action), do: "history"

  defp operation_stage(%{progress: %{"stage" => "waiting_dns"}}), do: "Ожидаем DNS"
  defp operation_stage(%{progress: %{"stage" => "dns_error"}}), do: "Ошибка DNS"
  defp operation_stage(%{status: "error"}), do: "Ошибка"
  defp operation_stage(%{status: "ok"}), do: "Готово"
  defp operation_stage(%{status: "unknown"}), do: "Результат неизвестен"
  defp operation_stage(%{status: "waiting_external"}), do: "Ожидает внешнего условия"
  defp operation_stage(%{status: "pending"}), do: "В очереди"
  defp operation_stage(_operation), do: "Выполняется"

  defp technical_action("instance_update"), do: "Обновление Delivest"
  defp technical_action("instance_move"), do: "Перенос франшизы"
  defp technical_action("instance_create"), do: "Создание франшизы"
  defp technical_action("domain_rollback"), do: "Откат адреса"
  defp technical_action("diagnostics"), do: "Диагностика"
  defp technical_action(action), do: action_label(action)

  defp technical_output(%{action: action}) when action in ~w(env_read env_write), do: nil
  defp technical_output(%{output: output}), do: output
  defp technical_output(%{result: result}) when result in [nil, %{}], do: nil
  defp technical_output(%{result: result}), do: Jason.encode!(result, pretty: true)

  defp api_tone(:ok), do: :success
  defp api_tone(:down), do: :error
  defp api_tone(_state), do: :muted

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path={~p"/instances/#{@instance.id}"}
      section_path={list_path(@search)}
    >
      <p :if={Bastion.Alerts.muted?(@instance)}>Тишина до {datetime(@instance.muted_until)}</p>
      <.action_confirmation />
      <% detail = @selected_operation %>
      <.infrastructure_dialog
        :if={detail}
        id={"technical-detail-#{@detail}"}
        title={technical_action(detail.action)}
        return_focus={"detail-#{@detail}"}
        variant="sheet"
        close_event="close_technical_detail"
      >
        <div class="bs-sheet-section">
          <.command_status status={detail.status} />
          <p class="bs-infra-muted text-sm">{datetime(detail.inserted_at)} · {detail.requested_by}</p>
          <p class="bs-infra-muted break-all text-xs">{detail.id}</p>
          <p :if={Map.get(detail, :finished_at)} class="text-sm">
            Завершено {datetime(detail.finished_at)}
          </p>
          <.link
            :if={detail.action == "instance_move"}
            navigate={
              ~p"/instances/#{@instance.id}/move?#{if @search == "", do: %{}, else: %{q: @search}}"
            }
            class="bs-link text-sm"
          >Открыть перенос</.link>
          <.link
            :if={match?(%Bastion.Nodes.Operation{}, detail)}
            navigate={~p"/operations?#{%{operation: detail.id}}"}
            class="bs-link text-sm hover:underline"
          >Открыть в журнале операций</.link>
          <%= if output = technical_output(detail) do %>
            <pre class="bs-technical-output">{output}</pre>
          <% else %>
            <p class="bs-infra-muted text-sm">Вывод недоступен</p>
          <% end %>
        </div>
      </.infrastructure_dialog>
      <BastionWeb.Measurement.card target={@instance} now={@measurement_time} />
      <header id="instance-overview" class="bs-infra-card bs-infra-section space-y-3">
        <div class="bs-infra-toolbar">
          <div class="flex flex-wrap items-center gap-2">
            <.site_state row={@franchise} />
            <.status_badge
              label={if @instance.transport == "node", do: "Node", else: "Agent"}
              tone={:muted}
            />
            <.link
              :if={@node_placement}
              navigate={~p"/nodes/#{@node_placement.node_id}"}
              class="bs-link text-sm"
            >{@node_placement.node.name}</.link>
            <span
              :if={@instance.transport == "node" && !@node_placement}
              class="bs-infra-muted text-sm"
            >
              Сервер не назначен
            </span>
          </div>
          <div class="flex flex-wrap items-center gap-x-3" id="instance-endpoints">
            <.open_link
              id="detail-server-open"
              host={@instance.hosts["api"]}
              kind="server"
              instance_name={@instance.name}
              compact
            />
            <.open_link
              id="detail-client-open"
              host={@instance.hosts["site"]}
              kind="client"
              instance_name={@instance.name}
              compact
            />
          </div>
          <div id="detail-version"><.version_cell version={@franchise.version} /></div>
        </div>
        <.link
          :if={operation = working_operation(@node_operations)}
          id="instance-active-operation"
          patch={tab_path(@instance.id, operation_tab(operation.action), @search)}
          class={["bs-infra-callout bs-link block", operation.status == "error" && "bs-danger"]}
        >
          {technical_action(operation.action)} · {operation_stage(operation)}
        </.link>
        <p :if={Enum.any?(@commands, &(&1.status in ["sent", "running"]))}>
          <.link patch={tab_path(@instance.id, "logs", @search)} class="bs-link text-sm">
            Выполняется команда агента
          </.link>
        </p>
        <.link
          :if={errors_count(@instance, @health) > 0}
          id="franchise-problem-summary"
          patch={tab_path(@instance.id, "errors", @search)}
          class="bs-link inline-flex flex-wrap items-center gap-2 text-sm"
        >
          <.status_badge label={"Проблемы · #{errors_count(@instance, @health)}"} tone={:warning} />
          <span :if={@health.problems != []}>{List.first(@health.problems)}</span>
        </.link>
      </header>

      <nav
        id="instance-modules"
        aria-label="Разделы франшизы"
        class="bs-page-tabs"
      >
        <.link
          :for={{tab, label} <- tabs_for(@instance)}
          id={"tab-#{tab}"}
          patch={tab_path(@instance.id, tab, @search)}
          aria-current={@tab == tab && "page"}
        >{label}</.link>
      </nav>

      <BastionWeb.InstanceLive.ManagedPanel.render context={assigns} />

      <div
        :if={@instance.transport != "node" and Maintenance.active?(@instance)}
        id="maintenance-active"
        class="bs-infra-callout text-sm flex flex-wrap items-center justify-between gap-3"
      >
        <span>Обслуживание до {datetime(@instance.maintenance_until)}. Сервис продолжает работать, простои не учитываются.</span>
        <.button
          id="maintenance-finish"
          type="button"
          variant="outline"
          phx-click="maintenance_finish"
          data-action-confirm="Завершить обслуживание сейчас?"
        >Завершить обслуживание</.button>
      </div>

      <div
        :if={@instance.transport != "node" and @instance.stopped_at}
        id="instance-stopped"
        class="bs-infra-callout flex items-start gap-2 text-sm"
      >
        <.icon name="circle-pause" class="size-5" />
        <span>
          Сайт выключен по плану {datetime(@instance.stopped_at)}. Пока его не включат,
          недоступность не считается ошибкой и уведомления не приходят.
        </span>
      </div>

      <.client_card
        :if={@tab in ~w(client settings)}
        instance={@instance}
        editing_client?={@editing_client?}
        client_form={@client_form}
        revealed_password={@revealed_password}
      />

      <section :if={@tab == "errors"} id="tab-errors-panel" class="space-y-3">
        <h2 class="font-semibold">Проблемы</h2>
        <section
          :if={@instance.transport != "node" && latest_errors(@instance) != []}
          id="latest-errors"
          class="bs-infra-card bs-infra-section"
        >
          <h2 class="font-semibold mb-3">Последние ошибки приложения</h2>
          <ul class="space-y-2 text-xs">
            <li
              :for={error <- latest_errors(@instance)}
              class="rounded-lg border border-error/20 bg-error/5 px-3 py-2 break-words"
            >
              <span class="bs-infra-muted">{error_time(error["inserted_at"])}</span>
              <span :if={error["source"]} class="font-semibold">{error["source"]}</span>
              {error["message"]}
            </li>
          </ul>
        </section>
        <p
          :if={errors_count(@instance, @health) == 0 && @incidents == []}
          class="text-sm bs-infra-muted"
        >
          Ошибок нет
        </p>

        <div :if={@health.problems != []} id="instance-problems" class="bs-alert">
          <ul class="list-disc pl-5">
            <li :for={problem <- @health.problems}>{problem}</li>
          </ul>
        </div>

        <div
          :for={
            {metric, since} <- if(@instance.transport != "node", do: @instance.load_alerts, else: %{})
          }
          id={"load-alert-#{metric}"}
          class="bs-alert bs-danger"
        >
          <.icon name="flame" class="size-5" />
          <span>
            {if metric == "cpu", do: "Процессор", else: "Память"} выше {Bastion.Metrics.Alerts.threshold()}% с {since_label(
              since
            )}
          </span>
        </div>

        <div
          :for={
            {key, _alert} = alert <-
              if(@instance.transport != "node", do: Enum.sort(@instance.site_alerts), else: [])
          }
          id={"site-alert-#{String.replace(key, ":", "-")}"}
          class="bs-alert bs-danger"
        >
          <.icon name={site_alert_icon(key)} class="size-5" />
          <span>{SiteAlerts.describe(alert)}</span>
        </div>

        <section
          :if={@instance.transport != "node" && CrmAlerts.problems(@instance) != []}
          id="crm-problems"
          class="bs-infra-card bs-infra-section space-y-2"
        >
          <h2 class="flex items-center gap-2 font-bold text-error">
            <.icon name="triangle-alert" class="size-5" /> Заказы не дошли до CRM
          </h2>
          <p class="text-xs text-base-content/70">
            За последние сутки: окончательно не отправленные и висящие в очереди дольше 5 минут.
            Неотправленные заказы нужно передать в CRM вручную, а потом нажать «Убрал».
            В Telegram приходят только заказы, которые окончательно не ушли.
          </p>
          <div class="overflow-x-auto">
            <table class="bs-franchise-detail-table">
              <tbody>
                <tr
                  :for={order <- CrmAlerts.problems(@instance)}
                  id={"crm-order-#{order["id"]}"}
                >
                  <td class="font-semibold whitespace-nowrap">№{order["number"]}</td>
                  <td class="whitespace-nowrap">
                    <.status_badge
                      label={if order["status"] == "failed", do: "Не ушёл", else: "В очереди"}
                      tone={if order["status"] == "failed", do: :error, else: :warning}
                    />
                  </td>
                  <td class="text-xs">{order["branch"]}</td>
                  <td class="text-xs text-base-content/70 max-w-80 break-words">
                    {order["error"]}
                  </td>
                  <td class="text-xs whitespace-nowrap bs-infra-muted">
                    {datetime(CrmAlerts.inserted_at(order))}
                  </td>
                  <td class="text-right">
                    <.button
                      type="button"
                      variant="outline"
                      phx-click="crm_dismiss"
                      phx-value-id={order["id"]}
                      title="Заказ передан вручную или ошибка исправлена"
                    >
                      <.icon name="check" class="size-4" /> Убрал
                    </.button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>

        <section :if={@incidents != []} class="bs-infra-card">
          <div class="bs-infra-section space-y-3">
            <h2 class="font-bold">Простои</h2>
            <div class="overflow-x-auto">
              <table id="incidents" class="bs-franchise-detail-table">
                <thead>
                  <tr>
                    <th>Начало</th>
                    <th>Длительность</th>
                    <th>Причина</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={incident <- @incidents} id={"incident-#{incident.id}"}>
                    <td class="whitespace-nowrap text-xs">{datetime(incident.started_at)}</td>
                    <td class="whitespace-nowrap">
                      {Downtime.format_duration(Downtime.duration(incident))}
                      <.status_badge :if={!incident.ended_at} label="Идёт" tone={:error} />
                    </td>
                    <td class="text-xs text-base-content/70">
                      {Enum.join(incident.problems, "; ")}
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </div>
        </section>
      </section>
      <BastionWeb.InstanceLive.AgentUpdatesPanel.render context={assigns} />
      <section :if={@tab == "state"} id="tab-state-panel" class="space-y-3">
        <section class="bs-infra-card bs-infra-section space-y-2" id="franchise-checks">
          <h2 class="font-semibold">Внешние проверки</h2>
          <dl class="bs-infra-facts">
            <div>
              <dt>Сайт</dt><dd><.site_state row={@franchise} details /></dd>
            </div>
            <div>
              <dt>API</dt><dd>
                <.status_badge label={Fleet.label(@api_state)} tone={api_tone(@api_state)} />
              </dd>
            </div>
            <div>
              <dt>Последняя проверка</dt><dd>{Fleet.time(@instance.checked_at)}</dd>
            </div>
          </dl>
        </section>
        <section
          :if={@instance.transport == "node"}
          class="bs-infra-card bs-infra-section space-y-2"
          id="node-monitoring"
        >
          <h2 class="font-semibold">Физический сервер</h2>
          <p :if={!@node_resources} class="bs-infra-muted text-sm">
            Показатели появятся после подключения сервера.
          </p>
          <dl :if={@node_resources} class="bs-infra-facts">
            <div>
              <dt>Связь с Node</dt>
              <dd>
                <.status_badge
                  label={if @node_resources.connected, do: "На связи", else: "Нет связи"}
                  tone={if @node_resources.connected, do: :success, else: :warning}
                />
              </dd>
            </div>
            <div>
              <dt>Состояние приложения</dt><dd>{observed_state(@node_placement.observed_state)}</dd>
            </div>
            <div>
              <dt>CPU</dt><dd>
                {if is_number(@node_resources.cpu),
                  do: percent(@node_resources.cpu),
                  else: "Нет данных"}
              </dd>
            </div>
            <div>
              <dt>Свободная RAM</dt><dd>{Fleet.capacity(@node_resources.ram)}</dd>
            </div>
            <div>
              <dt>Свободно на диске</dt><dd>{Fleet.capacity(@node_resources.disk)}</dd>
            </div>
            <div>
              <dt>Замер ресурсов</dt><dd>{Fleet.time(@node_placement.node.sampled_at)}</dd>
            </div>
          </dl>
          <p
            :for={warning <- (@node_resources && @node_resources.warnings) || []}
            class="bs-alert text-sm"
          >
            {warning}
          </p>
        </section>
        <section id="uptime" class="bs-infra-card">
          <div class="bs-infra-section space-y-3">
            <h2 class="font-bold">Доступность</h2>
            <div class="grid grid-cols-1 min-[480px]:grid-cols-3 gap-2">
              <div :for={period <- Downtime.periods()} class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">{Downtime.format_period(period)}</div>
                <div class={[
                  "text-xl font-bold tabular-nums",
                  uptime_class(@uptime[period].uptime)
                ]}>
                  {format_uptime(@uptime[period].uptime)}
                </div>
                <div class="text-xs bs-infra-muted">
                  простой {Downtime.format_duration(@uptime[period].down_seconds)}
                </div>
              </div>
            </div>
          </div>
        </section>
        <section
          :if={@instance.transport != "node" && app_stats?(@instance)}
          id="app-stats"
          class="bs-infra-card"
        >
          <div class="bs-infra-section space-y-3">
            <h2 class="font-bold">Приложение</h2>
            <div class="grid gap-2 sm:grid-cols-2">
              <div class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">Заказы за час</div>
                <div class="text-xl font-bold tabular-nums">
                  {get_in(@instance.status, ["orders", "last_hour"]) || "—"}
                </div>
                <div class="text-xs bs-infra-muted">
                  обычно {get_in(@instance.status, ["orders", "usual"]) || "—"}
                </div>
              </div>
              <div class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">База данных</div>
                <div class="text-xl font-bold tabular-nums">
                  {database_size(@instance)}
                </div>
                <div class="text-xs bs-infra-muted">
                  свободно на диске {free_disk(@instance)}
                </div>
              </div>
            </div>
          </div>
        </section>

        <section :if={@instance.transport != "node"} id="load" class="bs-infra-card">
          <div class="bs-infra-section space-y-4">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 class="font-bold">Физический сервер</h2>
                <p class="text-xs bs-infra-muted">
                  CPU и RAM всего хоста, включая остальные сервисы
                </p>
              </div>
              <p :if={@load} class="bs-infra-muted text-xs">
                Замер {Fleet.time(@load.at)} · {if Health.stale?(@instance, DateTime.utc_now()),
                  do: "Агент давно не присылал данные",
                  else:
                    if(DateTime.diff(DateTime.utc_now(), @load.at) <= 120,
                      do: "Свежие показатели",
                      else: "Нет свежих показателей"
                    )}
              </p>
              <div role="group" aria-label="Период графика" class="bs-page-tabs">
                <.button
                  :for={period <- Metrics.periods()}
                  type="button"
                  aria-pressed={to_string(@metrics_period == period)}
                  phx-click="metrics_period"
                  phx-value-period={period}
                  variant="outline"
                >
                  {Metrics.period_label(period)}
                </.button>
              </div>
            </div>

            <div :if={@load} id="load-now" class="grid grid-cols-1 min-[480px]:grid-cols-3 gap-2">
              <div class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">CPU хоста</div>
                <div class="text-xl font-bold tabular-nums">
                  {(@load.cpu && percent(@load.cpu)) || "—"}
                </div>
                <div :if={@load.cpus} class="text-xs bs-infra-muted">
                  {@load.cpus} ядер
                </div>
              </div>
              <div class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">RAM хоста</div>
                <div class="text-xl font-bold tabular-nums">
                  {(@load.memory && percent(@load.memory)) || "—"}
                </div>
                <div
                  :if={@load.memory_total_kb}
                  class="text-xs bs-infra-muted tabular-nums"
                >
                  {gigabytes(@load.memory_used_kb)} из {gigabytes(@load.memory_total_kb)}
                </div>
              </div>
              <div class="bs-infra-callout">
                <div class="text-xs bs-infra-muted">Load average</div>
                <div class="text-xl font-bold tabular-nums">
                  {(@load.load && :erlang.float_to_binary(@load.load, decimals: 2)) || "—"}
                </div>
                <div class="text-xs bs-infra-muted">за минуту</div>
              </div>
            </div>

            <p :if={!@load} class="text-sm bs-infra-muted">
              Агент ещё не присылал нагрузку. Если это длится дольше пары минут, обновите агента на сервере.
            </p>

            <div class="grid gap-4 md:grid-cols-2">
              <.load_chart
                id="load-cpu"
                title="Процессор"
                series={@load_series}
                field={:cpu}
                color="text-primary"
              />
              <.load_chart
                id="load-memory"
                title="Память"
                series={@load_series}
                field={:memory}
                color="text-info"
              />
            </div>
          </div>
        </section>
      </section>
      <BastionWeb.InstanceLive.SnapshotsPanel.render context={assigns} />
      <section
        :if={@tab == "logs" and @instance.transport != "node"}
        id="tab-logs-panel"
        class="space-y-3"
      >
        <div class="bs-infra-toolbar">
          <h2 class="font-semibold">Логи и диагностика</h2>
          <.button
            type="button"
            id="technical-details-open"
            variant="outline"
            data-open-dialog="technical-details"
          >
            Контейнеры и проверки
          </.button>
        </div>
        <.infrastructure_dialog
          id="technical-details"
          title="Контейнеры и проверки"
          return_focus="technical-details-open"
          variant="sheet"
        >
          <p class="mt-2 mb-4 text-xs bs-infra-muted">
            Версия агента: {@instance.agent_version || "—"} · образ {agent_revision(@instance)}
          </p>
          <div class="grid gap-4 md:grid-cols-2">
            <section class="bs-infra-card">
              <div class="bs-infra-section">
                <h2 class="font-bold">Контейнеры</h2>
                <table id="containers" class="bs-infra-table">
                  <tbody>
                    <tr :for={container <- containers(@instance)}>
                      <td class="font-semibold">{container["service"]}</td>
                      <td class={
                        (container["state"] == "running" && "bs-status-success") || "bs-danger"
                      }>
                        {container["state"]}
                      </td>
                      <td class="text-xs bs-infra-muted">{container["status"]}</td>
                      <td class="font-mono text-xs">
                        {container["version"] || String.slice(container["revision"] || "", 0, 7)}
                      </td>
                      <td
                        class={[
                          "text-xs tabular-nums whitespace-nowrap",
                          (container["restarts"] || 0) > 0 && "bs-status-warning"
                        ]}
                        title="Сколько раз docker перезапускал контейнер после падения"
                      >
                        <span :if={is_integer(container["restarts"])}>
                          ↻ {container["restarts"]}
                        </span>
                      </td>
                    </tr>
                    <tr :if={containers(@instance) == []}>
                      <td class="bs-infra-muted">Нет данных</td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </section>

            <section class="bs-infra-card">
              <div class="bs-infra-section">
                <h2 class="font-bold">Проверки</h2>
                <table id="checks" class="bs-infra-table">
                  <thead>
                    <tr>
                      <th></th>
                      <th>Изнутри</th>
                      <th>Снаружи</th>
                      <th>Сертификат</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr :for={kind <- ["api", "site"]}>
                      <td class="font-semibold">
                        {if kind == "api", do: "Server", else: "Client"}
                      </td>
                      <td><.check check={(@instance.status || %{})["checks"][kind]} /></td>
                      <td><.check check={@instance.external[kind]} /></td>
                      <td>
                        <% days =
                          cert_days((@instance.external[kind] || %{})["cert_expires_at"]) %>
                        <span :if={days} class={days < 14 && "bs-status-warning"}>{days} дн.</span>
                        <span :if={!days} class="bs-infra-muted">—</span>
                      </td>
                    </tr>
                  </tbody>
                </table>
                <p class="text-xs bs-infra-muted">
                  Диск: {(disk_percent(@instance) && "#{disk_percent(@instance)}% занято") ||
                    "—"} ·
                  проверено снаружи {ago(@instance.checked_at)}
                </p>
              </div>
            </section>
          </div>
        </.infrastructure_dialog>
        <section class="bs-infra-card">
          <div class="bs-infra-section gap-3">
            <h2 class="font-bold">Логи</h2>
            <.form
              for={@logs_form}
              id="logs-form"
              phx-submit="logs"
              class="bs-infra-form bs-technical-log-form"
            >
              <.input
                field={@logs_form[:service]}
                type="select"
                label="Сервис"
                options={[{"Все сервисы", ""} | Enum.map(services(@instance), &{&1, &1})]}
              />
              <.input
                field={@logs_form[:tail]}
                unit="строк"
                type="number"
                label="Объём журнала"
                min="1"
                max="2000"
                required
              />
              <.button
                type="submit"
                variant="outline"
                disabled={!@instance.online || busy?(@commands)}
              >
                Показать
              </.button>
            </.form>
          </div>
        </section>

        <section class="space-y-2">
          <h2 class="font-bold">Команды и их вывод</h2>
          <div :if={@commands == []} class="text-sm bs-infra-muted">
            Команд ещё не было
          </div>
          <ul :if={@commands != []} class="bs-infra-card bs-technical-list">
            <li :for={command <- @commands} id={"command-#{command.id}"} class="bs-infra-toolbar">
              <div class="min-w-0 space-y-1">
                <p class="text-sm font-semibold">{action_label(command.action)}</p>
                <p class="bs-infra-muted text-xs">
                  {datetime(command.inserted_at)} · {command.requested_by}
                  <span :if={command.args["service"]}> · {command.args["service"]}</span>
                  <span :if={command.args["release"]}> · v{command.args["release"]["version"]}</span>
                </p>
              </div>
              <div class="flex flex-wrap items-center gap-2">
                <.command_status status={command.status} />
                <.technical_detail_button record={command} label="Вывод" />
              </div>
            </li>
          </ul>
        </section>
      </section>
      <section
        :if={@tab == "history" and @instance.transport != "node"}
        id="tab-history-panel"
        class="space-y-3"
      >
        <section class="bs-infra-card bs-infra-section space-y-3">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <h2 class="font-semibold">Последние операции</h2>
          </div>
          <p class="text-sm">Обновление через Bastion: {operation_label(@operations.update)}</p>
          <p class="text-sm">
            Восстановление бэкапа через Bastion: {operation_label(@operations.restore)}
          </p>
        </section>
        <section
          id="maintenance-history"
          class="bs-infra-card bs-infra-section space-y-3"
        >
          <h2 class="font-semibold">Окна обслуживания</h2>
          <p :if={@maintenance_windows == []} class="text-sm bs-infra-muted">
            Пока не было
          </p>
          <div
            :for={window <- @maintenance_windows}
            id={"maintenance-window-#{window.id}"}
            class="border-t border-[var(--bs-border)] pt-2 text-sm"
          >
            {datetime(window.started_at)} — {datetime(window.ended_at || window.scheduled_end_at)}
            <span
              :if={is_nil(window.ended_at) && Maintenance.active?(@instance)}
              class="bs-status-success"
            >· идёт</span>
          </div>
        </section>
      </section>
      <BastionWeb.InstanceLive.SettingsPanel.render context={assigns} />
    </Layouts.app>
    """
  end

  attr :record, :map, required: true
  attr :label, :string, required: true

  defp technical_detail_button(assigns) do
    ~H"""
    <.button
      id={"detail-#{@record.id}"}
      type="button"
      variant="outline"
      phx-click="open_technical_detail"
      phx-value-id={@record.id}
      aria-haspopup="dialog"
    >
      {@label}
    </.button>
    """
  end

  attr :instance, :map, required: true
  attr :editing_client?, :boolean, required: true
  attr :client_form, :map, required: true
  attr :revealed_password, :string, default: nil

  defp client_card(assigns) do
    ~H"""
    <section
      id="client-card"
      class="bs-infra-card bs-infra-section space-y-3"
    >
      <div class="flex items-center justify-between gap-3">
        <h2 class="font-semibold">Клиент и подписка</h2>
        <.button
          id="edit-client"
          type="button"
          phx-click="edit_client"
          variant="outline"
        >Изменить</.button>
      </div>
      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <div :if={@instance.transport != "node"} id="client-payment" class="space-y-2">
          <div class="text-xs bs-infra-muted">Подписка</div>
          <.payment_date date={@instance.payment_due_on} />
        </div>
        <div id="client-contact" class="space-y-2">
          <div class="text-xs bs-infra-muted">Телефон клиента</div>
          <p class="text-sm">{@instance.contact_phone || "Не указан"}</p>
          <div class="flex flex-col items-start gap-1">
            <a
              :for={link <- String.split(@instance.social_links || "", ~r/\s+/, trim: true)}
              href={link}
              target="_blank"
              rel="noopener noreferrer"
              class="bs-link max-w-full break-all text-sm"
            >{link} ↗</a>
          </div>
        </div>
        <div id="admin-credentials" class="space-y-2">
          <div class="text-xs bs-infra-muted">Доступ в админку</div>
          <p class="text-sm">{@instance.admin_login || "Логин не указан"}</p>
          <div
            :if={@instance.admin_password_encrypted}
            class="flex flex-wrap items-center gap-3"
          >
            <span id="saved-password" class="break-all font-mono text-sm">{@revealed_password ||
              "••••••••"}</span>
            <button
              id="toggle-password"
              type="button"
              phx-click={if @revealed_password, do: "hide_password", else: "reveal_password"}
              class="bs-link text-xs"
            >{if @revealed_password, do: "Скрыть", else: "Показать"}</button>
          </div>
          <p :if={!@instance.admin_password_encrypted} class="text-sm text-base-content/40">
            {if @instance.transport == "node",
              do: "Ожидаем безопасную передачу доступа от ноды",
              else: "Пароль не сохранён"}
          </p>
        </div>
      </div>
    </section>
    <.infrastructure_dialog
      :if={@editing_client?}
      id="client-edit-dialog"
      title="Клиент и подписка"
      return_focus="edit-client"
      close_event="cancel_client"
      request_close
    >
      <.form
        for={@client_form}
        id="client-form"
        phx-submit="save_client"
        phx-hook="DraftForm"
        class="bs-infra-form"
      >
        <.section_tabs id="client-tabs">
          <:panel title="Контакты">
            <.input
              field={@client_form[:contact_phone]}
              type="tel"
              label="Телефон клиента"
            />
            <div class="sm:col-span-2">
              <.input
                field={@client_form[:social_links]}
                type="textarea"
                label="Ссылки на соцсети"
                placeholder="https://t.me/username"
              />
            </div>
          </:panel>
          <:panel :if={@instance.transport != "node"} title="Подписка и доступ">
            <.input
              :if={@instance.transport != "node"}
              field={@client_form[:payment_due_on]}
              type="date"
              label="Дата оплаты / оплачено до"
            />
            <.input
              :if={@instance.transport != "node"}
              field={@client_form[:admin_login]}
              type="text"
              label="Логин от админки"
              autocomplete="off"
            />
            <.input
              :if={@instance.transport != "node"}
              field={@client_form[:admin_password]}
              type="password"
              label="Новый пароль от админки"
              value=""
              autocomplete="new-password"
              placeholder="Оставьте пустым, чтобы сохранить текущий"
            />
            <p
              :if={@instance.transport != "node"}
              class="sm:col-span-2 text-xs text-base-content/50"
            >
              Одно уведомление в Telegram в день оплаты, с 09:00 по Москве. {if !Bastion.Telegram.configured?(),
                do: "Telegram пока не настроен."}
            </p>
          </:panel>
        </.section_tabs>
        <div class="bs-infra-actions bs-infra-divider">
          <.button
            id="save-client"
            type="submit"
            phx-disable-with="Сохраняю…"
            variant="primary"
          >Сохранить</.button>
          <.button
            id="cancel-client"
            data-discard
            type="button"
            phx-click="cancel_client"
            variant="outline"
          >Отмена</.button>
        </div>
      </.form>
    </.infrastructure_dialog>
    """
  end

  defp observed_state("running"), do: "Работает"
  defp observed_state("stopped"), do: "Остановлено"
  defp observed_state("error"), do: "Ошибка"
  defp observed_state(_), do: "Нет подтверждённого состояния"
end
