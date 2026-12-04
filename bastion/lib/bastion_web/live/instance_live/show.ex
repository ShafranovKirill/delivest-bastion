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
    Images,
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
           env_form: to_form(%{"content" => ""}),
           env_request: nil,
           env_loaded?: false,
           env_open?: false,
           maintenance_form: to_form(%{"minutes" => "30"}),
           release_form: to_form(%{}, as: :release),
           rename_form: to_form(%{"name" => instance.name}, as: :instance),
           dump_form: to_form(%{}),
           detail: nil,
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
    requested = params["tab"]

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
          detail: nil,
          env_loaded?: false,
          env_open?: false,
          env_request: nil,
          env_form: to_form(%{"content" => ""})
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

    {:noreply, load_metrics(socket)}
  end

  defp tabs_for(%{transport: "node"}), do: @node_tabs
  defp tabs_for(_instance), do: @tabs

  defp tab_path(id, tab, search) do
    params = if tab == "client", do: %{}, else: %{tab: tab}
    params = if search == "", do: params, else: Map.put(params, :q, search)
    ~p"/instances/#{id}?#{params}"
  end

  defp list_path(""), do: ~p"/instances"
  defp list_path(search), do: ~p"/instances?#{%{q: search}}"

  @impl true
  def handle_event("open_technical_detail", %{"id" => id}, socket) do
    {:noreply, assign(socket, :detail, id)}
  end

  def handle_event("close_technical_detail", _, socket) do
    socket = assign(socket, :detail, nil)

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
    do: {:noreply, assign(socket, :env_open?, false)}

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

  def handle_event("env_load", _params, %{assigns: %{env_loaded?: true}} = socket),
    do: {:noreply, assign(socket, :env_open?, true)}

  def handle_event("env_load", _params, socket), do: handle_event("env_reload", %{}, socket)

  def handle_event("env_reload", _params, socket) do
    {:noreply,
     send_command(socket, "env_read", %{}, &assign(&1, env_request: &2.id, env_open?: true))}
  end

  def handle_event(
        "recover_env",
        %{"env_open" => "true", "content" => content},
        %{assigns: %{tab: "settings", instance: %{transport: "agent"}}} = socket
      ) do
    {:noreply,
     assign(socket,
       env_form: to_form(%{"content" => content}),
       env_loaded?: true,
       env_open?: true
     )}
  end

  def handle_event("recover_env", _, socket), do: {:noreply, socket}

  def handle_event("env_change", %{"content" => content}, socket),
    do: {:noreply, assign(socket, env_form: to_form(%{"content" => content}))}

  def handle_event("env_save", %{"content" => content}, socket) do
    socket = assign(socket, env_form: to_form(%{"content" => content}))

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
        {:error, reason} -> put_flash(socket, :error, "Бэкап не начат: #{snapshot_error(reason)}")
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
        {:ok, _} ->
          put_flash(socket, :info, "Нода создаёт полную копию")

        {:error, reason} ->
          put_flash(socket, :error, "Копия не начата: #{snapshot_error(reason)}")
      end

    {:noreply, load_backups(socket)}
  end

  def handle_event("managed_database_backup", _, socket) do
    socket =
      case ManagedSnapshots.start_database(socket.assigns.instance, socket.assigns.current_admin) do
        {:ok, _} -> put_flash(socket, :info, "Нода создаёт дамп PostgreSQL")
        {:error, :not_running} -> put_flash(socket, :error, "Сначала запустите франшизу")
        {:error, reason} -> put_flash(socket, :error, "Дамп не начат: #{snapshot_error(reason)}")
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
      %{restore_checked_at: checked, restore_evidence: evidence, error: error} = snapshot
      when not is_nil(checked) and not is_nil(error) ->
        case ManagedSnapshots.confirm_restore(snapshot.id, socket.assigns.current_admin, evidence) do
          {:ok, _} ->
            {:noreply,
             socket |> load_backups() |> put_flash(:info, "Очистка прежних копий повторена")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Очистка не выполнена: #{inspect(reason)}")}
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

  def handle_async(:managed_latest, _result, socket),
    do: {:noreply, assign(socket, managed_latest: nil, managed_release_state: :error)}

  defp maybe_fetch_managed_latest(socket) do
    socket = assign(socket, managed_latest: nil, managed_release_state: :loading)

    if connected?(socket) and socket.assigns.instance.transport == "node",
      do: start_async(socket, :managed_latest, fn -> Releases.Managed.latest() end),
      else: socket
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
      if command.id == socket.assigns.env_request and command.status == "error",
        do: socket |> assign(env_request: nil) |> put_flash(:error, "Не удалось загрузить .env"),
        else: socket

    {:noreply,
     socket
     |> load_commands()
     |> assign(last_update_command: Instances.last_update_command(id))}
  end

  def handle_info({:backup_updated, _backup}, socket), do: {:noreply, load_backups(socket)}
  def handle_info({:snapshot_updated, _snapshot}, socket), do: {:noreply, load_backups(socket)}
  def handle_info(:nodes_updated, socket), do: {:noreply, reload(socket)}

  def handle_info(
        {:node_operation_updated, %{instance_id: id}},
        %{assigns: %{instance: %{id: id}}} = socket
      ),
      do: {:noreply, reload(socket)}

  def handle_info({:env_loaded, %{id: id}, content}, %{assigns: %{env_request: id}} = socket) do
    {:noreply,
     assign(socket,
       env_form: to_form(%{"content" => content}),
       env_request: nil,
       env_loaded?: true
     )}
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
      nil -> push_navigate(socket, to: ~p"/instances")
      instance -> assign_instance(socket, instance)
    end
  end

  defp assign_instance(socket, instance) do
    now = DateTime.utc_now()
    placement = Nodes.placement_for(instance.id)
    version = Versions.instance_version(instance, placement, ManagedCatalog.latest())

    assign(socket,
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

  defp snapshot_point(snapshot) do
    case DateTime.from_iso8601(snapshot.release_compatibility["captured_at"] || "") do
      {:ok, at, _offset} -> datetime(at)
      _ -> datetime(snapshot.finished_at)
    end
  end

  defp gigabytes(kb), do: :erlang.float_to_binary(kb / 1_048_576, decimals: 1) <> " ГБ"

  defp backups_supported?(instance), do: Backups.supported?(instance)
  defp snapshots_supported?(instance), do: Snapshots.supported?(instance)
  defp snapshot_error(:busy), do: "уже выполняется другая операция"
  defp snapshot_error(:offline), do: "агент не на связи"
  defp snapshot_error(:unsupported), do: "агент не поддерживает полный слепок"
  defp snapshot_error(:storage_unavailable), do: "хранилище не настроено"
  defp snapshot_error(:offsite_storage_unavailable), do: "удалённое S3 не настроено"
  defp snapshot_error(:encryption_key_unavailable), do: "не настроен ключ шифрования"

  defp snapshot_error(reason) when reason in [:backup_disk_low, :backup_disk_unknown],
    do: Bastion.BackupSpace.error_message(reason)

  defp snapshot_error(reason) when is_binary(reason), do: reason
  defp snapshot_error(reason), do: inspect(reason)
  defp snapshot_stale?(nil), do: false

  defp snapshot_stale?(snapshot),
    do: DateTime.diff(DateTime.utc_now(), snapshot.finished_at) > 86_400

  defp format_size(nil), do: "—"
  defp format_size(bytes) when bytes < 1_048_576, do: "#{max(div(bytes, 1024), 1)} КБ"
  defp format_size(bytes), do: :erlang.float_to_binary(bytes / 1_048_576, decimals: 1) <> " МБ"

  defp load_commands(socket),
    do: assign(socket, commands: Instances.list_commands(socket.assigns.instance.id))

  defp containers(%{status: %{"containers" => containers}}), do: containers
  defp containers(_instance), do: []

  defp start_needed?(%{stopped_at: stopped_at} = instance) do
    not is_nil(stopped_at) or
      Enum.any?(containers(instance), fn container ->
        container["service"] in ["server", "client"] and container["state"] != "running"
      end)
  end

  defp services(instance),
    do: instance |> containers() |> Enum.map(& &1["service"]) |> Enum.filter(&is_binary/1)

  defp env_supported?(instance), do: "env_write" in instance.actions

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

  defp confirmed_release(%{status: %{"rollback" => %{"current" => current}}})
       when is_map(current),
       do: current

  defp confirmed_release(_), do: %{}

  defp last_attempt(%{status: %{"rollback" => %{"attempt" => attempt}}})
       when is_map(attempt),
       do: attempt

  defp last_attempt(_), do: %{}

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

  defp missing_env(%{status: %{"env" => %{"missing" => missing}}}) when is_list(missing),
    do: missing

  defp missing_env(_instance), do: []

  # app_logs keeps UTC without an offset.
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

  defp upload_error(:too_large), do: "файл больше 5 ГБ"
  defp upload_error(:too_many_files), do: "можно только один файл"
  defp upload_error(error), do: to_string(error)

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
      <.action_confirmation />
      <% detail = Enum.find(@commands ++ @node_operations, &(&1.id == @detail)) %>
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

      <section
        :if={@instance.transport == "node" and @tab in ~w(updates backups settings placement history)}
        id={"tab-#{@tab}-panel"}
        class="bs-infra-card bs-infra-section space-y-4"
      >
        <div :if={@tab == "placement"} class="flex flex-wrap items-center justify-between gap-3">
          <h2 class="font-semibold">Управление через Delivest Node</h2>
          <.link
            :if={@node_placement}
            navigate={~p"/nodes/#{@node_placement.node_id}"}
            class="bs-link text-sm"
          >{@node_placement && @node_placement.node.name}</.link>
        </div>
        <p :if={@tab == "placement" && @node_placement} class="text-sm bs-infra-muted">
          Compose-проект {@node_placement.project_name} · 127.0.0.1:{@node_placement.gateway_port} · Фактически {@node_placement.observed_state ||
            "нет данных"} · Цель {@instance.desired_state || "не задана"}
        </p>
        <div :if={@tab == "updates"} class="space-y-3">
          <div class="bs-infra-toolbar">
            <h2 class="font-semibold">Обновление Delivest</h2>
            <div class="flex flex-wrap gap-2">
              <button
                id="managed-refresh-release"
                type="button"
                class="bs-button bs-button-outline"
                phx-click="refresh_latest"
                disabled={@managed_release_state == :loading}
              >
                Проверить обновления
              </button>
              <a
                :if={@managed_latest}
                href={"https://github.com/ShafranovKirill/delivest/releases/tag/v#{@managed_latest.version}"}
                class="bs-button bs-button-outline"
                target="_blank"
                rel="noopener noreferrer"
              >Что изменилось</a>
            </div>
          </div>
          <dl class="bs-infra-facts">
            <div>
              <dt>Установлен</dt><dd>
                {(@node_placement && @node_placement.observed_release) || "Нет данных"}
              </dd>
            </div>
            <div>
              <dt>Опубликован</dt><dd>
                {(@managed_latest && @managed_latest.version) || "Нет данных"}
              </dd>
            </div>
          </dl>
          <p :if={@managed_release_state == :loading} class="bs-infra-muted text-sm" role="status">
            Проверяем каталог релизов…
          </p>
          <p :if={@managed_release_state == :error} class="bs-danger text-sm" role="alert">
            Каталог релизов недоступен. Повторите проверку.
          </p>
          <% update = Enum.find(@node_operations, &(&1.action == "instance_update")) %>
          <div :if={update} id="managed-update-result" class="bs-infra-callout bs-infra-toolbar">
            <div class="flex flex-wrap items-center gap-2">
              <.command_status status={update.status} />
              <span class="text-sm">{update.result["reason"] || update.result["message"] ||
                operation_stage(update)}</span>
            </div>
            <.technical_detail_button record={update} label="Результат" />
          </div>
        </div>
        <div
          :if={@tab == "settings"}
          id="mobile-registry-card"
          class="bs-infra-card bs-infra-section space-y-3"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3 class="font-semibold">Мобильные приложения</h3>
            <button
              id="mobile-registry-reconcile"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="mobile_registry_reconcile"
            >Сверить</button>
          </div>
          <p id="mobile-registry-status" class="text-sm bs-infra-muted">
            {mobile_registry_status(MobileRegistry.status(@mobile_registry, @node_placement))}
          </p>
          <p
            :if={@mobile_registry && @mobile_registry.received_at}
            class="text-xs bs-infra-muted"
          >
            Ревизия {@mobile_registry.registry_revision} · получено {datetime(
              @mobile_registry.received_at
            )} · наблюдалось {datetime(@mobile_registry.observed_at)}
          </p>
          <p
            :if={
              @mobile_registry && @mobile_registry.received_at && @mobile_registry.applications == []
            }
            id="mobile-registry-empty"
            class="text-sm"
          >
            Регистраций нет
          </p>
          <div
            :for={app <- (@mobile_registry && @mobile_registry.applications) || []}
            id={"mobile-app-#{app["app_id"]}"}
            class="border-t border-[var(--bs-border)] pt-3 text-sm space-y-1"
          >
            <p class="font-medium">{app["brand"]} · Android · {app["environment"]}</p>
            <p class="font-mono text-xs">{app["app_id"]} · {app["application_id"]}</p>
            <p>API: {app["api_domain"]} · контракт v{app["api_contract_version"]}</p>
            <p>Подтверждённая публикация: {app["published_version"] || "нет данных"}</p>
            <a
              :if={app["rustore_url"]}
              href={app["rustore_url"]}
              target="_blank"
              rel="noopener noreferrer"
              class="bs-link"
            >RuStore</a>
          </div>
        </div>
        <div :if={@node_placement && @tab in ~w(placement updates)} class="flex flex-wrap gap-2">
          <.link
            :if={@tab == "placement"}
            id="move-franchise"
            navigate={
              ~p"/instances/#{@instance.id}/move?#{if @search == "", do: %{}, else: %{q: @search}}"
            }
            class="bs-button bs-button-outline"
          >Перенести</.link>
          <button
            :if={
              @tab == "updates" && @managed_latest &&
                @managed_latest.version != @node_placement.observed_release
            }
            id="managed-update"
            type="button"
            class="bs-button bs-button-primary"
            phx-click="managed_update"
            phx-value-version={@managed_latest && @managed_latest.version}
            data-action-confirm={"Обновить #{@instance.name} до v#{@managed_latest.version}?"}
          >Обновить Delivest</button>
          <.infrastructure_menu
            :if={@tab == "placement"}
            id="managed-placement-menu"
            label="Действия с размещением"
          >
            <button
              :for={
                {action, label} <- [
                  {"status", "Проверить состояние"},
                  {"diagnostics", "Запустить диагностику"},
                  {"start", "Запустить"},
                  {"stop", "Остановить"}
                ]
              }
              type="button"
              class="bs-menu-item"
              phx-click="managed_command"
              phx-value-action={action}
              data-action-confirm={
                if action == "stop", do: "Остановить франшизу? Витрина станет недоступна."
              }
            >{label}</button>
            <button type="button" class="bs-menu-item bs-danger" data-open-dialog="managed-delete">Удалить установку</button>
          </.infrastructure_menu>
        </div>
        <div
          :if={@tab == "backups"}
          id="managed-backups"
          class="bs-infra-card bs-infra-section space-y-2 text-sm"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3 class="font-semibold">Полная резервная копия</h3>
            <button
              id="managed-snapshot-now"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="managed_snapshot"
              disabled={@managed_snapshot_current && @managed_snapshot_current.status == "pending"}
              data-action-confirm="Создать полную копию? Выбранная франшиза остановится на время копирования."
            >Создать копию</button>
          </div>
          <p :if={@managed_snapshot_current && @managed_snapshot_current.status == "pending"}>
            Копирование выполняется.
          </p>
          <p
            :if={@managed_snapshot_current && @managed_snapshot_current.status == "error"}
            class="bs-danger"
          >
            Последняя попытка завершилась ошибкой: {@managed_snapshot_current.error}
          </p>
          <p :if={@managed_snapshot_latest}>
            Последняя копия: {snapshot_point(@managed_snapshot_latest)} · {format_size(
              @managed_snapshot_latest.size
            )} · целостность архива проверена · {if @managed_snapshot_latest.restore_checked_at,
              do: "восстановление проверено",
              else: "восстановление не проверено"}
          </p>
          <p
            :if={@managed_last_drill}
            id="managed-recovery-drill"
          >
            Автоматическая проверка PostgreSQL и тома медиа · {datetime(@managed_last_drill.drill_at)} · {if @managed_last_drill.drill_status ==
                                                                                                               "ok",
                                                                                                             do:
                                                                                                               "Пройдена",
                                                                                                             else:
                                                                                                               @managed_last_drill.drill_result[
                                                                                                                 "reason"
                                                                                                               ]}
          </p>
          <div :if={@managed_snapshot_restore_checked} id="managed-restore-point">
            <p>
              Последняя подтверждённая точка восстановления: {snapshot_point(
                @managed_snapshot_restore_checked
              )}
            </p>
            <.link
              :if={
                !@managed_snapshot_latest ||
                  @managed_snapshot_latest.id != @managed_snapshot_restore_checked.id
              }
              href={~p"/backups/snapshots/#{@managed_snapshot_restore_checked.id}/download"}
              class="bs-link"
            >Скачать проверенную копию</.link>
            <code class="block break-all">SHA-256 {@managed_snapshot_restore_checked.checksum}</code>
          </div>
          <.link
            :if={@managed_snapshot_latest}
            id="managed-snapshot-download"
            href={~p"/backups/snapshots/#{@managed_snapshot_latest.id}/download"}
            class="bs-button bs-button-outline"
          >
            Скачать копию
          </.link>
          <code
            :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
            class="block break-all"
          >SHA-256 {@managed_snapshot_latest.checksum}</code>
          <p :if={!@managed_snapshot_latest}>Пригодной копии пока нет.</p>
          <p
            :if={@managed_snapshot_latest && @managed_snapshot_latest.error}
            class="bs-status-warning"
          >
            {@managed_snapshot_latest.error}
          </p>
          <button
            :if={
              @managed_snapshot_latest && @managed_snapshot_latest.restore_checked_at &&
                @managed_snapshot_latest.error
            }
            type="button"
            class="bs-button bs-button-outline"
            phx-click="managed_retry_prune"
          >
            Повторить очистку прежних копий
          </button>
          <button
            :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
            id="managed-restore-check-open"
            type="button"
            class="bs-button bs-button-outline"
            data-open-dialog="managed-restore-check"
          >Отметить проверку восстановления</button>
          <.infrastructure_dialog
            :if={@managed_snapshot_latest && !@managed_snapshot_latest.restore_checked_at}
            id="managed-restore-check"
            title="Проверка восстановления"
            return_focus="managed-restore-check-open"
          >
            <.form
              for={@restore_check_form}
              id="managed-restore-check-form"
              phx-submit="managed_restore_checked"
              class="bs-infra-form"
            >
              <input type="hidden" name="snapshot_id" value={@managed_snapshot_latest.id} />
              <.input
                field={@restore_check_form[:evidence]}
                label="Протокол изолированного восстановления"
                required
                minlength="10"
              />
              <button
                type="submit"
                class="bs-button bs-button-outline"
                data-action-key={@managed_snapshot_latest.id}
                data-action-confirm="Подтвердить фактически выполненное восстановление этой копии? После отметки предыдущая копия может быть удалена по политике хранения."
              >
                Подтвердить проверку восстановления
              </button>
            </.form>
          </.infrastructure_dialog>
          <p
            :if={@managed_snapshot_latest && snapshot_stale?(@managed_snapshot_latest)}
            class="bs-status-warning"
          >
            Последней копии больше суток.
          </p>
        </div>
        <div
          :if={@tab == "backups"}
          id="managed-database-backups"
          class="bs-infra-card bs-infra-section space-y-2 text-sm"
        >
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h3 class="font-semibold">Дамп PostgreSQL</h3>
            <button
              id="managed-database-backup-now"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="managed_database_backup"
              disabled={
                !@node_placement || @node_placement.observed_state != "running" ||
                  (@managed_database_current &&
                     @managed_database_current.status in ["pending", "uploaded"])
              }
            >Создать дамп</button>
          </div>
          <p class="bs-infra-muted">
            Содержит только базу данных. Для полного восстановления нужна копия с файлами.
          </p>
          <p :if={
            @managed_database_current && @managed_database_current.status in ["pending", "uploaded"]
          }>
            Подготавливается дамп PostgreSQL.
          </p>
          <p
            :if={@managed_database_current && @managed_database_current.status == "error"}
            class="bs-danger"
          >
            Последняя попытка завершилась ошибкой: {@managed_database_current.error}
          </p>
          <p :if={@managed_database_latest}>
            Последний дамп: {snapshot_point(@managed_database_latest)} · {format_size(
              @managed_database_latest.size
            )}
          </p>
          <.link
            :if={@managed_database_latest}
            href={~p"/backups/snapshots/#{@managed_database_latest.id}/download"}
            class="bs-button bs-button-outline"
          >Скачать дамп</.link>
        </div>
        <% diagnostics =
          if @tab == "placement", do: Enum.find(@node_operations, &(&1.action == "diagnostics")) %>
        <div
          :if={diagnostics}
          id="managed-diagnostics"
          class="bs-infra-card bs-infra-section text-sm"
        >
          <div class="bs-infra-toolbar">
            <div class="flex flex-wrap items-center gap-2">
              Диагностика <.command_status status={diagnostics.status} />
            </div>
            <.technical_detail_button record={diagnostics} label="Результат" />
          </div>
        </div>
        <div
          :if={@tab == "placement"}
          id="managed-creation"
          class="bs-infra-card bs-infra-section text-sm space-y-2"
        >
          <% creation = Enum.find(@node_operations, &(&1.action == "instance_create")) %>
          <p>
            Релиз: {@instance.desired_release || "не выбран"}. Создание: {case creation do
              nil -> "не начато"
              %{progress: %{"stage" => "cancelled"}} -> "отменена"
              op -> op.progress["stage"] || op.status
            end}.
          </p>
          <p
            :if={creation && creation.status == "error" && is_binary(creation.result["reason"])}
            class="bs-danger break-words"
          >
            {creation.result["reason"]}
          </p>
          <div class="flex flex-wrap gap-2">
            <button
              :if={creation && creation.progress["stage"] != "cancelled"}
              id="managed-retry-create"
              class="bs-button bs-button-outline"
              phx-click="managed_retry_create"
            >Повторить создание</button>
            <button
              :if={
                creation && creation.status == "waiting_external" &&
                  creation.progress["stage"] in ~w(waiting_dns dns_error)
              }
              id="managed-cancel-create"
              class="bs-button bs-button-outline"
              phx-click="managed_cancel_create"
              data-action-confirm="Отменить заявку до отправки команды агенту? Франшиза, размещение и DNS-записи останутся."
            >Отменить заявку</button>
            <button
              :if={
                creation && creation.status == "error" && creation.progress["stage"] != "cancelled"
              }
              id="managed-cleanup"
              class="bs-button bs-button-outline"
              phx-click="managed_cleanup"
              data-action-confirm="Очистить только неудачную установку? Данные остаются на ноде."
            >Очистить неудачную</button>
          </div>
        </div>
        <div
          :if={@tab == "settings"}
          id="managed-domains"
          class="bs-infra-card bs-infra-section space-y-3"
        >
          <h3 class="font-semibold">Адреса</h3>
          <div :if={rollback = Enum.find(@node_operations, &(&1.action == "domain_rollback"))}>
            <p :if={rollback.status in ~w(error unknown)} class="text-sm bs-status-warning">
              Откат адреса не завершён: {rollback.status}. Старый адрес остаётся основным в Bastion.
            </p>
            <button
              :if={rollback.status in ~w(error unknown)}
              id="managed-retry-rollback"
              class="bs-button bs-button-outline"
              phx-click="managed_retry_rollback"
            >Повторить откат</button>
          </div>
          <p class="text-sm bs-infra-muted">
            Добавьте новый домен в разделе «Домены», затем подготовьте его при работающем сайте. После проверки HTTPS откройте адрес в браузере и подтвердите проверку.
          </p>
          <.link navigate={~p"/domains"} class="bs-link text-sm">Реестр доменов</.link>
          <div
            :for={binding <- @domain_bindings}
            id={"binding-#{binding.id}"}
            class="flex flex-wrap items-center gap-2 text-sm bs-infra-card p-3"
          >
            <span>{binding.purpose}: {binding.domain.hostname}</span>
            <.domain_badge state={binding.state} />
            <span :if={binding.primary} class="bs-infra-muted">Основной</span>
            <button
              id={"managed-release-#{binding.id}"}
              type="button"
              class="bs-button bs-button-outline"
              phx-click="managed_release_domain"
              phx-value-binding-id={binding.id}
              data-action-confirm="Освободить этот адрес? Витрина может перестать открываться."
            >Освободить</button>
            <button
              :if={binding.state in ~w(reserved waiting_dns error)}
              class="bs-button bs-button-outline"
              phx-click="managed_prepare_domain"
              phx-value-binding-id={binding.id}
            >Подготовить</button>
            <button
              :if={binding.purpose == "site" and binding.state == "connected" and !binding.primary}
              class="bs-button bs-button-outline"
              phx-click="managed_confirm_browser"
              phx-value-binding-id={binding.id}
              data-action-confirm="Вы открыли новый адрес в браузере и проверили витрину, вход и корзину?"
            >Подтвердить браузер</button>
            <button
              :if={
                binding.purpose == "site" and binding.state == "connected" and !binding.primary and
                  binding.observed_records["browser_verification"]
              }
              class="bs-button bs-button-primary"
              data-action-confirm={"Сделать #{binding.domain.hostname} основным адресом франшизы?"}
              phx-click="managed_activate_domain"
              phx-value-binding-id={binding.id}
            >Сделать основным</button>
          </div>
        </div>
        <.infrastructure_dialog
          :if={@tab == "placement" && @node_placement}
          id="managed-delete"
          title="Удалить установку"
          return_focus="managed-placement-menu"
        >
          <p>
            Сначала остановите франшизу и освободите все адреса выше. После подтверждения нода удалит её контейнеры, тома, локальные файлы и маршруты. Внешние резервные копии сохраняются.
          </p>
          <p>ID франшизы: <code>{@instance.id}</code></p>
          <.form
            for={@delete_form}
            id="managed-delete-form"
            phx-submit="managed_delete"
            class="bs-infra-form"
          >
            <.input
              field={@delete_form[:confirm_instance_id]}
              label="Введите ID франшизы"
            />
            <button
              type="submit"
              class="bs-button bs-button-danger"
              disabled={
                @domain_bindings != [] || @instance.desired_state != "stopped" ||
                  @node_placement.observed_state != "stopped"
              }
              data-action-confirm="Удалить данные только этой франшизы с ноды?"
            >
              Удалить установку
            </button>
          </.form>
        </.infrastructure_dialog>
        <div :if={@tab == "settings"} class="bs-infra-toolbar">
          <span class="text-sm">Название франшизы</span>
          <button
            id="rename-managed-open"
            type="button"
            class="bs-button bs-button-outline"
            data-open-dialog="rename-managed-dialog"
          >
            Переименовать
          </button>
        </div>
        <.infrastructure_dialog
          :if={@tab == "settings"}
          id="rename-managed-dialog"
          title="Название франшизы"
          return_focus="rename-managed-open"
        >
          <.form
            for={@rename_form}
            id="rename-managed-form"
            phx-change="change_managed_name"
            phx-submit="rename_managed"
            class="bs-infra-form"
          >
            <.input field={@rename_form[:name]} label="Название франшизы" required />
            <div class="bs-infra-actions">
              <button type="button" class="bs-button bs-button-outline" data-close-dialog>Отмена</button>
              <button type="submit" class="bs-button bs-button-primary">Сохранить</button>
            </div>
          </.form>
        </.infrastructure_dialog>
        <h2 :if={@tab == "history"} class="font-semibold">История операций</h2>
        <p :if={@tab == "history" && @node_operations == []} class="bs-infra-muted text-sm">
          Операций пока нет
        </p>
        <ul :if={@tab == "history" && @node_operations != []} class="bs-technical-list">
          <li :for={operation <- @node_operations} class="bs-infra-toolbar">
            <div class="min-w-0 space-y-1">
              <p class="font-medium text-sm">{technical_action(operation.action)}</p>
              <p class="bs-infra-muted text-xs">
                {datetime(operation.inserted_at)} · {operation.requested_by}
              </p>
            </div>
            <div class="flex flex-wrap items-center gap-2">
              <.command_status status={operation.status} />
              <.technical_detail_button record={operation} label="Подробности" />
            </div>
          </li>
        </ul>
      </section>

      <div
        :if={@instance.transport != "node" and Maintenance.active?(@instance)}
        id="maintenance-active"
        class="bs-infra-callout text-sm flex flex-wrap items-center justify-between gap-3"
      >
        <span>Обслуживание до {datetime(@instance.maintenance_until)}. Сервис продолжает работать, простои не учитываются.</span>
        <button
          id="maintenance-finish"
          type="button"
          class="bs-button bs-button-outline"
          phx-click="maintenance_finish"
          data-action-confirm="Завершить обслуживание сейчас?"
        >Завершить обслуживание</button>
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
                    <button
                      type="button"
                      class="bs-button bs-button-outline"
                      phx-click="crm_dismiss"
                      phx-value-id={order["id"]}
                      title="Заказ передан вручную или ошибка исправлена"
                    >
                      <.icon name="check" class="size-4" /> Убрал
                    </button>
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
      <section
        :if={@tab == "updates" and @instance.transport != "node"}
        id="tab-updates-panel"
        class="space-y-3"
      >
        <div class="flex flex-wrap items-center justify-between gap-4">
          <.site_version instance={@instance} />
          <div id="instance-actions" class="space-y-2">
            <div id="latest-release" class="text-sm">
              Последняя стабильная:
              <strong>{if @latest_release, do: @latest_release.version, else: "—"}</strong>
              <a
                :if={@latest_release}
                href={"https://github.com/ShafranovKirill/delivest/releases/tag/v#{@latest_release.version}"}
                target="_blank"
                rel="noopener noreferrer"
                class="bs-link ml-2 underline"
              >Что изменилось</a>
              <span :if={@latest_loading?} class="bs-spinner"></span>
              <button
                :if={@latest_error?}
                id="refresh-latest"
                type="button"
                class="bs-button bs-link"
                phx-click="refresh_latest"
              >Повторить проверку</button>
              <p :if={@latest_error?} class="bs-status-warning">
                Не удалось проверить релизы GitHub.
              </p>
            </div>
            <.form for={@release_form} id="release-form" phx-submit="install_release">
              <button
                id="instance-update"
                type="submit"
                class="bs-button bs-button-primary"
                disabled={
                  is_nil(@latest_release) || @latest_loading? ||
                    !Releases.newer?(
                      @latest_release.version,
                      confirmed_release(@instance)["version"]
                    ) ||
                    !@instance.online || busy?(@commands) ||
                    "release_manifest_v1" not in @instance.capabilities
                }
                data-action-confirm={
                  @latest_release && "Обновить сайт до v#{@latest_release.version}?"
                }
              >
                <.icon name="refresh-cw" class="size-4" /> {cond do
                  @latest_release -> "Обновить до #{@latest_release.version}"
                  @latest_error? -> "Обновление недоступно"
                  true -> "Проверяем версию"
                end}
              </button>
            </.form>
            <p
              :if={
                @latest_release &&
                  !Releases.newer?(
                    @latest_release.version,
                    confirmed_release(@instance)["version"]
                  )
              }
              id="release-current"
              class="text-sm bs-status-success"
            >
              {if @latest_release.version == confirmed_release(@instance)["version"],
                do: "Установлена актуальная версия.",
                else: "Установленная версия новее последней стабильной."}
            </p>
            <p
              :if={"release_manifest_v1" not in @instance.capabilities}
              id="agent-upgrade-required"
              class="text-sm bs-status-warning"
            >
              Сначала обновите агент для установки выбранной версии.
            </p>
          </div>
        </div>
        <button
          id="release-details-open"
          type="button"
          class="bs-button bs-button-outline"
          data-open-dialog="release-details"
        >
          Подробности версии
        </button>
        <.infrastructure_dialog
          id="release-details"
          title="Подробности версии"
          return_focus="release-details-open"
          variant="sheet"
        >
          <div id="release-state" class="bs-sheet-section text-sm space-y-2">
            <p>
              Подтверждённая версия сайта:
              <strong>{confirmed_release(@instance)["version"] || "—"}</strong>
            </p>
            <p>
              Digest server:
              <code>{get_in(confirmed_release(@instance), ["digest", "server"]) || "—"}</code>
            </p>
            <p>
              Digest client:
              <code>{get_in(confirmed_release(@instance), ["digest", "client"]) || "—"}</code>
            </p>
            <p>
              Агент: {get_in(@instance.status || %{}, ["agent", "version"]) ||
                @instance.agent_version || "—"} · digest
              <code>{get_in(@instance.status || %{}, ["agent", "digest"]) || "—"}</code>
            </p>
            <p :if={last_attempt(@instance) != %{}}>
              Последняя попытка: {last_attempt(@instance)["version"] || "—"} · {last_attempt(
                @instance
              )[
                "status"
              ] || "выполняется"} · {last_attempt(@instance)["error"]}
            </p>
            <p :if={@last_update_command} id="last-update-command">
              Цель {get_in(@last_update_command.args, ["release", "version"]) || "—"} · команда {@last_update_command.id} · {@last_update_command.status} · {@last_update_command.output}
            </p>
          </div>
        </.infrastructure_dialog>
      </section>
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
                <button
                  :for={period <- Metrics.periods()}
                  type="button"
                  aria-pressed={to_string(@metrics_period == period)}
                  phx-click="metrics_period"
                  phx-value-period={period}
                  class="bs-button"
                >
                  {Metrics.period_label(period)}
                </button>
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
      <section
        :if={@tab == "backups" and @instance.transport != "node"}
        id="tab-backups-panel"
        class="space-y-3"
      >
        <section id="full-snapshot" class="bs-infra-card">
          <div class="bs-infra-section gap-3">
            <div class="flex flex-wrap items-start justify-between gap-2">
              <div>
                <h2 class="font-bold">Полный слепок франшизы</h2>
                <p class="text-xs bs-infra-muted">
                  База и все файлы. Создаётся ежедневно в 00:30 UTC (03:30 МСК); во время создания сайт останавливается.
                  Хранится последняя проверенная копия. Архив содержит приватные файлы и ключи интеграций.
                </p>
              </div>
              <button
                id="snapshot-now"
                type="button"
                class="bs-button bs-button-outline"
                phx-click="full_snapshot"
                disabled={
                  !@instance.online || busy?(@commands) || !snapshots_supported?(@instance) ||
                    (@snapshot_current && @snapshot_current.status == "pending")
                }
                data-action-confirm="Создать полный слепок сейчас? На время копирования сайт будет остановлен."
              >
                Создать сейчас
              </button>
            </div>
            <p :if={!snapshots_supported?(@instance)} class="text-sm bs-status-warning">
              Агент этого экземпляра не поддерживает полный слепок.
            </p>
            <p
              :if={@snapshot_current && @snapshot_current.status == "pending"}
              id="snapshot-pending"
              class="text-sm bs-infra-muted"
            >
              Новый слепок создаётся. Последний готовый доступен ниже.
            </p>
            <p
              :if={@snapshot_current && @snapshot_current.status == "error"}
              id="snapshot-error"
              class="text-sm bs-danger"
            >
              Последняя попытка не удалась: {@snapshot_current.error}
            </p>
            <p
              :if={snapshot_stale?(@snapshot_latest)}
              id="snapshot-stale"
              class="text-sm bs-status-warning"
            >
              Последнему готовому слепку больше суток.
            </p>
            <div
              :if={@snapshot_latest}
              id="snapshot-latest"
              class="flex flex-wrap items-center gap-3 text-sm"
            >
              <span>Готовый слепок: {datetime(@snapshot_latest.finished_at)}</span>
              <span>{format_size(@snapshot_latest.size)}</span>
              <.status_badge label="проверен" tone={:success} />
              <.link
                id="snapshot-download"
                href={~p"/backups/snapshots/#{@snapshot_latest.id}/download"}
                class="bs-button bs-button-outline"
              >
                <.icon name="download" class="size-4" /> Скачать
              </.link>
            </div>
            <p :if={!@snapshot_latest} id="snapshot-empty" class="text-sm bs-infra-muted">
              Готового слепка пока нет.
            </p>
          </div>
        </section>
        <section id="backups" class="bs-infra-card">
          <div class="bs-infra-section gap-3">
            <div class="flex flex-wrap items-start justify-between gap-2">
              <div>
                <h2 class="font-bold">Бэкапы базы</h2>
                <p class="text-xs bs-infra-muted">
                  Каждый день в 00:00 UTC (03:00 МСК) и перед каждым обновлением, хранятся последние {Backups.keep()}.
                  Каждый бэкап бастион целиком читает pg_restore, а если настроено внешнее хранилище, кладёт туда копию.
                  Логи сайта в бэкап не входят.
                  Восстановить можно из бэкапа этой сети или из своего файла.
                  При восстановлении сервер ненадолго выключается, а прежняя база остаётся рядом как
                  &lt;имя базы&gt;_before_restore до следующего восстановления.
                </p>
              </div>
              <button
                id="backup-now"
                type="button"
                class="bs-button bs-button-outline"
                phx-click="backup"
                disabled={!@instance.online || busy?(@commands) || !backups_supported?(@instance)}
              >
                <.icon name="database" class="size-4" /> Сделать бэкап
              </button>
            </div>

            <p :if={!backups_supported?(@instance)} class="text-sm bs-status-warning">
              Агент этого экземпляра не умеет делать бэкапы, сначала обновите экземпляр.
            </p>

            <div class="overflow-x-auto">
              <table id="backup-list" class="bs-infra-table">
                <thead>
                  <tr>
                    <th>Дата</th><th>Размер</th><th>Состояние</th><th>Инициатор</th><th>Действия</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={backup <- @backups} id={"backup-#{backup.id}"}>
                    <td class="whitespace-nowrap text-xs">{datetime(backup.inserted_at)}</td>
                    <td data-label="Размер" class="tabular-nums">{format_size(backup.size)}</td>
                    <td>
                      <.status_badge :if={backup.status == "ok"} label="готов" tone={:success} />
                      <.status_badge :if={backup.status == "pending"} label="идёт" tone={:info} />
                      <.status_badge
                        :if={backup.status == "error"}
                        label="ошибка"
                        tone={:error}
                      />
                      <span
                        :if={backup.verify_status == "ok"}
                        class="bs-badge"
                        data-tone="muted"
                        title="pg_restore прочитал бэкап целиком, данные заказов на месте"
                      >
                        проверен
                      </span>
                      <span :if={backup.verify_status == "error"} class="bs-badge" data-tone="error">
                        не читается
                      </span>
                      <span
                        :if={backup.offsite_at}
                        class="bs-badge"
                        data-tone="muted"
                        title="Копия лежит во внешнем хранилище"
                      >
                        <.icon name="cloud-upload" class="size-3" /> копия
                      </span>
                      <span
                        :if={backup.error}
                        class="block text-xs bs-danger whitespace-pre-wrap"
                      >
                        {backup.error}
                      </span>
                      <span
                        :if={backup.verify_error || backup.offsite_error}
                        class="block text-xs bs-danger whitespace-pre-wrap"
                      >
                        {backup.verify_error || backup.offsite_error}
                      </span>
                    </td>
                    <td data-label="Инициатор" class="text-xs bs-infra-muted">
                      {backup.requested_by}
                    </td>
                    <td class="bs-infra-row-actions">
                      <.link
                        :if={backup.status == "ok"}
                        href={~p"/backups/#{backup.id}/download"}
                        class="bs-button"
                      >
                        <.icon name="download" class="size-4" /> Скачать
                      </.link>
                      <button
                        :if={backup.status == "ok"}
                        type="button"
                        class="bs-button bs-danger"
                        phx-click="restore"
                        phx-value-backup_id={backup.id}
                        disabled={
                          !@instance.online || busy?(@commands) ||
                            !backups_supported?(@instance)
                        }
                        data-action-confirm={"Восстановить базу #{@instance.name} из бэкапа от #{datetime(backup.inserted_at)}? Всё, что появилось после него, пропадёт из рабочей базы."}
                      >
                        Восстановить
                      </button>
                    </td>
                  </tr>
                  <tr :if={@backups == []}>
                    <td class="bs-infra-muted">Бэкапов ещё нет</td>
                  </tr>
                </tbody>
              </table>
            </div>

            <button
              id="restore-file-open"
              type="button"
              class="bs-button bs-button-outline"
              data-open-dialog="restore-file-panel"
            >
              Загрузить дамп для восстановления
            </button>
            <.infrastructure_dialog
              id="restore-file-panel"
              title="Восстановить из файла"
              return_focus="restore-file-open"
              variant="sheet"
            >
              <.form
                for={@dump_form}
                id="restore-file"
                phx-change="validate_dump"
                phx-submit="restore_file"
                class="bs-infra-form"
              >
                <span class="text-sm bs-infra-muted">
                  Восстановить из своего файла: дамп pg_dump -Fc, например скачанный здесь же .dump.
                </span>
                <div class="flex flex-wrap items-center gap-2">
                  <label class="bs-button bs-button-outline bs-file-picker">
                    Выбрать файл <.live_file_input upload={@uploads.dump} class="sr-only" />
                  </label>
                  <button
                    type="submit"
                    class="bs-button bs-danger bs-button-outline"
                    disabled={
                      @uploads.dump.entries == [] || !@instance.online || busy?(@commands) ||
                        !backups_supported?(@instance)
                    }
                    data-action-confirm={"Заменить базу #{@instance.name} базой из файла? Текущие данные пропадут из рабочей базы."}
                  >
                    <.icon name="upload" class="size-4" /> Восстановить из файла
                  </button>
                </div>
                <div :for={entry <- @uploads.dump.entries} class="text-xs space-y-1">
                  <div class="flex items-center gap-2">
                    <span class="font-semibold">{entry.client_name}</span>
                    <span class="bs-infra-muted">{format_size(entry.client_size)}</span>
                    <progress
                      aria-label={"Загрузка #{entry.client_name}"}
                      class="bs-transfer-progress"
                      value={entry.progress}
                      max="100"
                    />
                  </div>
                  <p :for={error <- upload_errors(@uploads.dump, entry)} class="bs-danger">
                    {upload_error(error)}
                  </p>
                </div>
                <p :for={error <- upload_errors(@uploads.dump)} class="bs-danger text-sm">
                  {upload_error(error)}
                </p>
              </.form>
            </.infrastructure_dialog>
          </div>
        </section>
      </section>
      <section
        :if={@tab == "logs" and @instance.transport != "node"}
        id="tab-logs-panel"
        class="space-y-3"
      >
        <div class="bs-infra-toolbar">
          <h2 class="font-semibold">Логи и диагностика</h2>
          <button
            type="button"
            id="technical-details-open"
            class="bs-button bs-button-outline"
            data-open-dialog="technical-details"
          >
            Контейнеры и проверки
          </button>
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
                type="number"
                label="Строк"
                min="1"
                max="2000"
                required
              />
              <button
                type="submit"
                class="bs-button bs-button-outline"
                disabled={!@instance.online || busy?(@commands)}
              >
                Показать
              </button>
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
      <section
        :if={@tab == "settings" and @instance.transport != "node"}
        id="tab-settings-panel"
        class="space-y-3"
      >
        <div class="flex flex-wrap gap-2">
          <button
            :if={!Maintenance.active?(@instance)}
            id="maintenance-open"
            type="button"
            class="bs-button bs-button-outline"
            phx-click="maintenance_toggle"
            aria-haspopup="dialog"
          >Обслуживание</button>

          <.infrastructure_dialog
            :if={@maintenance_open? && !Maintenance.active?(@instance)}
            id="maintenance-dialog"
            title="Режим обслуживания"
            return_focus="maintenance-open"
            close_event="maintenance_toggle"
          >
            <.form
              :if={@maintenance_open? && !Maintenance.active?(@instance)}
              for={@maintenance_form}
              id="maintenance-form"
              phx-submit="maintenance_start"
              class="bs-infra-form"
              data-action-confirm="Включить режим обслуживания? Простои в это время не будут учитываться, но сервис продолжит работать."
            >
              <p class="w-full text-xs bs-infra-muted">
                Сайты продолжат работать. Плановый период исключается из расчёта доступности и завершится автоматически.
              </p>
              <.input
                field={@maintenance_form[:minutes]}
                type="select"
                label="Длительность обслуживания"
                options={[
                  {"15 минут", "15"},
                  {"30 минут", "30"},
                  {"60 минут", "60"},
                  {"120 минут", "120"}
                ]}
              />
              <button id="maintenance-start" type="submit" class="bs-button bs-button-outline">Включить на выбранное время</button>
            </.form>
          </.infrastructure_dialog>
          <button
            :if={start_needed?(@instance)}
            id="instance-start"
            type="button"
            class="bs-button bs-button-outline"
            phx-click="command"
            phx-value-action="start"
            disabled={!@instance.online || busy?(@commands)}
          >
            Включить
          </button>
        </div>
        <section id="env" class="bs-infra-card">
          <div class="bs-infra-section gap-3">
            <div class="flex flex-wrap items-start justify-between gap-2">
              <div>
                <h2 class="font-bold">Переменные окружения (.env)</h2>
                <p class="text-xs bs-infra-muted">
                  После сохранения прежний файл остаётся в .env.bak, а сервисы пересоздаются с новыми значениями.
                  Свои переменные агент подхватит только после ручного перезапуска.
                </p>
              </div>
              <button
                id="env-load"
                type="button"
                class="bs-button bs-button-outline"
                phx-click="env_load"
                disabled={
                  !@instance.online || busy?(@commands) || !env_supported?(@instance) ||
                    @env_request
                }
              >
                <span :if={@env_request} class="bs-spinner"></span>
                <.icon :if={!@env_request} name="download" class="size-4" />
                {if @env_loaded?, do: "Открыть редактор", else: "Загрузить"}
              </button>
            </div>
            <div
              :if={missing_env(@instance) != []}
              id="env-missing"
              class="bs-infra-callout flex items-start gap-2 py-2 text-sm"
            >
              <.icon name="triangle-alert" class="size-5" />
              <span>
                В .env нет переменных, которые есть в .env.example новой версии: <span class="font-mono">{Enum.join(missing_env(@instance), ", ")}</span>.
                Добавьте их, если они нужны этому сайту.
              </span>
            </div>
            <p :if={!env_supported?(@instance)} class="text-sm bs-status-warning">
              Агент этого экземпляра не умеет работать с .env, сначала обновите экземпляр.
            </p>

            <.infrastructure_dialog
              id={if @env_open?, do: "env-editor", else: "env-editor-closed"}
              title="Переменные окружения (.env)"
              return_focus="env-load"
              variant="sheet"
              close_event={if @env_open?, do: "close_env"}
            >
              <p :if={@env_request} class="bs-infra-muted mt-3 text-sm" role="status">
                Загружаем .env…
              </p>
              <button
                :if={!@env_request}
                id="env-reload"
                type="button"
                class="bs-button bs-button-outline mt-3"
                phx-click="env_reload"
                disabled={!@instance.online || busy?(@commands)}
                data-action-confirm={
                  if @env_loaded?, do: "Перечитать .env с сервера? Текст в редакторе будет заменён."
                }
              >Перечитать с сервера</button>
              <.form
                for={if @env_open? && @env_loaded?, do: @env_form, else: to_form(%{"content" => ""})}
                id="env-form"
                phx-change="env_change"
                phx-auto-recover="recover_env"
                phx-submit="env_save"
                class="bs-infra-form"
                hidden={!@env_open? || !@env_loaded? || not is_nil(@env_request)}
              >
                <input
                  type="hidden"
                  name="env_open"
                  value={if @env_open? && @env_loaded?, do: "true", else: "false"}
                />
                <.input
                  name="content"
                  id="content"
                  value={if @env_open? && @env_loaded?, do: @env_form[:content].value, else: ""}
                  type="textarea"
                  label="Содержимое .env"
                  rows="18"
                  spellcheck="false"
                  autocomplete="off"
                  class="bs-input bs-textarea font-mono text-xs leading-relaxed"
                />
                <button
                  type="submit"
                  class="bs-button bs-button-primary"
                  disabled={
                    !@env_open? || !@env_loaded? || !@instance.online || busy?(@commands) ||
                      not is_nil(@env_request)
                  }
                  data-action-confirm="Сохранить .env и пересоздать сервисы с новыми значениями?"
                >
                  <.icon name="check" class="size-4" /> Сохранить и применить
                </button>
              </.form>
            </.infrastructure_dialog>
          </div>
        </section>

        <section id="agent" class="bs-infra-card">
          <div class="bs-infra-section gap-3">
            <div class="flex flex-wrap items-start justify-between gap-2">
              <div>
                <h2 class="font-bold">Агент</h2>
                <p class="text-xs bs-infra-muted">
                  Версия {@instance.agent_version || "—"} · образ
                  <span class="font-mono">{agent_revision(@instance)}</span>
                  <.status_badge
                    :if={Images.agent_outdated?(@instance)}
                    label="есть новее"
                    tone={:info}
                  />
                </p>
                <p class="text-xs bs-infra-muted">
                  Агент скачает свой новый образ и пересоздаст себя, заодно подхватит новый .env.
                  Сайт при этом работает, бастион на несколько секунд потеряет связь с агентом.
                </p>
              </div>
              <.form
                :if={
                  "agent_update" in @instance.actions and
                    "release_manifest_v1" in @instance.capabilities
                }
                for={@agent_release_form}
                id="agent-release-form"
                phx-submit="install_agent_release"
                class="flex flex-wrap items-end gap-2"
              >
                <button
                  id="agent-update"
                  type="submit"
                  class="bs-button bs-button-outline"
                  disabled={
                    is_nil(@latest_release) || @latest_loading? ||
                      !Releases.newer?(
                        @latest_release.version,
                        get_in(@instance.status || %{}, ["agent", "version"]) ||
                          @instance.agent_version
                      ) ||
                      !@instance.online || busy?(@commands)
                  }
                  data-action-confirm={
                    @latest_release && "Обновить агента до v#{@latest_release.version}?"
                  }
                >
                  <.icon name="refresh-cw" class="size-4" /> {cond do
                    @latest_release -> "Обновить агента до #{@latest_release.version}"
                    @latest_error? -> "Обновление недоступно"
                    true -> "Проверяем версию"
                  end}
                </button>
              </.form>
              <p :if={@latest_error?} class="text-sm bs-status-warning">
                Не удалось проверить релизы.
                <button type="button" phx-click="refresh_latest" class="bs-button bs-link">Повторить</button>
              </p>
              <button
                :if={
                  "agent_update" in @instance.actions and
                    "release_manifest_v1" not in @instance.capabilities
                }
                id="agent-update"
                type="button"
                class="bs-button bs-button-outline"
                phx-click="command"
                phx-value-action="agent_update"
                disabled={!@instance.online || busy?(@commands)}
                data-action-confirm="Обновить агент до версии с поддержкой выбора релиза?"
              >
                <.icon name="refresh-cw" class="size-4" /> Обновить агента
              </button>
            </div>
            <p :if={"agent_update" not in @instance.actions} class="text-sm bs-status-warning">
              Этот агент не умеет обновлять себя. Один раз обновите его на сервере:
              <code class="font-mono text-xs">docker compose pull agent && docker compose up -d agent</code>
            </p>
          </div>
        </section>

        <section id="instance-management" class="bs-infra-card bs-infra-section bs-infra-toolbar">
          <h2 class="font-semibold">Управление</h2>
          <.infrastructure_menu id="agent-actions-menu" label="Действия с франшизой">
            <button
              id="instance-restart"
              type="button"
              class="bs-menu-item"
              phx-click="command"
              phx-value-action="restart"
              disabled={!@instance.online || busy?(@commands)}
              data-action-confirm="Перезапустить сайт?"
            >Перезапустить</button>

            <button
              id="instance-stop"
              type="button"
              class="bs-menu-item bs-danger"
              phx-click="command"
              phx-value-action="stop"
              disabled={!@instance.online || busy?(@commands)}
              data-action-confirm="Выключить сайт? Агент останется на связи."
            >
              Выключить сайт
            </button>
            <button
              id="delete-instance"
              type="button"
              class="bs-menu-item bs-danger"
              phx-click="delete"
              data-action-confirm="Удалить экземпляр из бастиона? Если агент снова подключится, экземпляр появится заново."
            >
              Удалить из бастиона
            </button>
          </.infrastructure_menu>
        </section>
      </section>
    </Layouts.app>
    """
  end

  attr :record, :map, required: true
  attr :label, :string, required: true

  defp technical_detail_button(assigns) do
    ~H"""
    <button
      id={"detail-#{@record.id}"}
      type="button"
      class="bs-button bs-button-outline"
      phx-click="open_technical_detail"
      phx-value-id={@record.id}
      aria-haspopup="dialog"
    >
      {@label}
    </button>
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
        <button
          id="edit-client"
          type="button"
          phx-click="edit_client"
          class="bs-button bs-button-outline"
        >Изменить</button>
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
        class="bs-infra-form sm:grid-cols-2"
      >
        <.input
          field={@client_form[:contact_phone]}
          type="tel"
          label="Телефон клиента"
        />
        <.input
          :if={@instance.transport != "node"}
          field={@client_form[:payment_due_on]}
          type="date"
          label="Дата оплаты / оплачено до"
        />
        <div class="sm:col-span-2">
          <.input
            field={@client_form[:social_links]}
            type="textarea"
            label="Ссылки на соцсети"
            placeholder="https://t.me/username"
          />
        </div>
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
        <div class="sm:col-span-2 bs-infra-actions bs-infra-divider">
          <button
            id="save-client"
            type="submit"
            phx-disable-with="Сохраняю…"
            class="bs-button bs-button-primary"
          >Сохранить</button>
          <button
            id="cancel-client"
            type="button"
            phx-click="cancel_client"
            class="bs-button bs-button-outline"
          >Отмена</button>
        </div>
      </.form>
    </.infrastructure_dialog>
    """
  end

  defp observed_state("running"), do: "Работает"
  defp observed_state("stopped"), do: "Остановлено"
  defp observed_state("error"), do: "Ошибка"
  defp observed_state(_), do: "Нет подтверждённого состояния"

  defp mobile_registry_status("current"), do: "Актуален"
  defp mobile_registry_status("stale"), do: "Устарел · нужна сверка"
  defp mobile_registry_status("conflict"), do: "Конфликт регистрации"
  defp mobile_registry_status("source_unavailable"), do: "Источник недоступен"
  defp mobile_registry_status(_), do: "Протокол пока не поддерживается"
end
