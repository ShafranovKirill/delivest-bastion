defmodule BastionWeb.InstanceLive.Index do
  use BastionWeb, :live_view
  alias BastionWeb.Shared.Page

  import BastionWeb.InstanceLive.Components, only: [health_badge: 1, open_link: 1]
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]
  import BastionWeb.InstanceLive.CreateWizard, only: [create_wizard: 1]
  import BastionWeb.InstanceLive.OverviewComponents, only: [site_state: 1, version_cell: 1]

  alias Bastion.{
    FranchiseOverview,
    Health,
    Images,
    Instances,
    ManagedCatalog,
    ManagedInstances,
    ManagedRollout,
    Nodes,
    Rollout,
    Versions
  }

  alias BastionWeb.Presence

  @tick :timer.seconds(15)
  @draft_salt "franchise creation draft"
  @draft_max_age 24 * 60 * 60

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Instances.subscribe()
      Nodes.subscribe()
      Nodes.subscribe_operation_updates()
      Phoenix.PubSub.subscribe(Bastion.PubSub, Presence.topic())
      :timer.send_interval(@tick, :tick)
    end

    {:ok,
     assign(socket,
       page_title: "Франшизы",
       search: nil,
       rollout: Rollout.state(),
       managed_rollout_open?: false,
       rollout_preview: nil,
       managed_rollout_draft: %{"scope" => "all", "instance_ids" => [], "canary_id" => ""},
       managed_rollout_error: nil,
       checking_images?: false,
       image_result: nil,
       create_draft: nil,
       create_step: nil,
       create_preview: nil,
       create_token: nil,
       create_error: nil,
       create_cancel_confirm?: false
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    search = if is_binary(params["q"]), do: params["q"], else: ""

    socket = socket |> assign(search: search, page: Page.params(params), order: %{}) |> load()

    {:noreply, restore_create(socket, params["draft"])}
  end

  defp restore_create(socket, nil), do: reset_create(socket)

  defp restore_create(socket, id) do
    with {:ok, ^id} <- Ecto.UUID.cast(id) do
      cond do
        socket.assigns.create_draft && socket.assigns.create_draft["instance_id"] == id ->
          socket

        operation = ManagedInstances.creation_operation(id, socket.assigns.current_admin) ->
          path = instance_path(operation.instance_id, socket.assigns.search)

          if connected?(socket),
            do: push_navigate(socket, to: path),
            else: redirect(socket, to: path)

        true ->
          socket
          |> assign(managed_rollout_open?: false, create_cancel_confirm?: false)
          |> assign_create(new_create_draft(id), 1)
      end
    else
      _ -> reset_create(socket)
    end
  end

  @impl true
  def handle_event("resize", params, socket),
    do:
      {:noreply,
       push_patch(socket, to: Page.change("/instances", socket.assigns.page, "resize", params))}

  def handle_event("search", %{"search" => query}, socket) do
    draft = socket.assigns.create_draft

    {:noreply,
     push_patch(socket, to: list_path(query, draft && draft["instance_id"]), replace: true)}
  end

  def handle_event(
        "open_create",
        _params,
        %{assigns: %{create_step: nil, managed_rollout_open?: false}} = socket
      ),
      do:
        {:noreply, push_patch(socket, to: list_path(socket.assigns.search, Ecto.UUID.generate()))}

  def handle_event("open_create", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_change",
        %{"franchise" => attrs},
        %{assigns: %{create_step: step, create_cancel_confirm?: false}} = socket
      )
      when step in 1..4 do
    draft = merge_create_step(socket.assigns.create_draft, step, attrs)
    {:noreply, assign_create(socket, draft, step)}
  end

  def handle_event("create_change", _params, socket), do: {:noreply, socket}

  def handle_event("create_recover", %{"draft_token" => token} = params, socket) do
    with %{assigns: %{create_draft: %{"instance_id" => id}, current_admin: actor}} <- socket,
         {:ok, {^actor, %{"instance_id" => ^id} = draft, step}} when step in 1..5 <-
           Phoenix.Token.verify(socket, @draft_salt, token, max_age: @draft_max_age) do
      draft = merge_create_step(draft, step, Map.get(params, "franchise", %{}))
      {:noreply, assign_create(socket, draft, step)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("create_recover", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_next",
        %{"franchise" => attrs},
        %{assigns: %{create_step: step, create_cancel_confirm?: false}} = socket
      )
      when step in 1..4 do
    draft = merge_create_step(socket.assigns.create_draft, step, attrs)

    case validate_create_step(step, draft, socket.assigns.ready_nodes) do
      {:ok, draft} -> {:noreply, assign_create(socket, draft, step + 1)}
      {:error, message} -> {:noreply, assign_create(socket, draft, step, message)}
    end
  end

  def handle_event("create_next", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_back",
        _params,
        %{assigns: %{create_step: step, create_cancel_confirm?: false}} = socket
      )
      when step in 2..5,
      do: {:noreply, assign_create(socket, socket.assigns.create_draft, step - 1)}

  def handle_event("create_back", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_cancel",
        _params,
        %{assigns: %{create_step: step, create_cancel_confirm?: false}} = socket
      )
      when step in 1..5 do
    draft = socket.assigns.create_draft

    filled? = draft != new_create_draft(draft["instance_id"])

    if filled? do
      {:noreply, assign(socket, create_cancel_confirm?: true)}
    else
      {:noreply, close_create(socket)}
    end
  end

  def handle_event("create_cancel", _params, socket), do: {:noreply, socket}

  def handle_event("create_keep", _params, %{assigns: %{create_cancel_confirm?: true}} = socket),
    do: {:noreply, assign(socket, create_cancel_confirm?: false)}

  def handle_event("create_keep", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_discard",
        _params,
        %{assigns: %{create_cancel_confirm?: true}} = socket
      ),
      do: {:noreply, close_create(socket)}

  def handle_event("create_discard", _params, socket), do: {:noreply, socket}

  def handle_event(
        "create_managed",
        _params,
        %{assigns: %{create_step: 5, create_cancel_confirm?: false}} = socket
      ) do
    create_managed(socket, create_attrs(socket.assigns.create_draft))
  end

  def handle_event("create_managed", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("rollout", _params, socket),
    do: {:noreply, put_flash(socket, :error, "Массовое обновление недоступно на этом экране")}

  def handle_event("rollout_cancel", _params, socket) do
    :ok = Rollout.cancel(socket.assigns.current_admin)
    {:noreply, assign(socket, rollout: Rollout.state())}
  end

  def handle_event("open_managed_rollout", _params, %{assigns: %{create_step: nil}} = socket),
    do:
      {:noreply,
       socket
       |> load()
       |> assign(managed_rollout_open?: true, managed_rollout_error: nil)
       |> capture_rollout_preview()}

  def handle_event("open_managed_rollout", _params, socket), do: {:noreply, socket}

  def handle_event("close_managed_rollout", _params, socket),
    do: {:noreply, assign(socket, :managed_rollout_open?, false)}

  def handle_event("managed_rollout_change", %{"managed_rollout" => attrs}, socket) do
    draft = %{
      "scope" => if(attrs["scope"] == "selected", do: "selected", else: "all"),
      "instance_ids" => Map.get(attrs, "instance_ids", []),
      "canary_id" => Map.get(attrs, "canary_id", "")
    }

    {:noreply, assign(socket, managed_rollout_draft: draft, managed_rollout_error: nil)}
  end

  def handle_event(
        "managed_rollout",
        %{"managed_rollout" => attrs},
        %{assigns: %{managed_rollout_open?: true}} = socket
      ) do
    socket = load(socket)
    release = socket.assigns.managed_release
    targets = selected_rollout_targets(socket.assigns.managed_targets, attrs)
    target_ids = Enum.map(targets, & &1.id)

    result =
      cond do
        active_managed_rollout?(socket.assigns.managed_rollout) ->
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

          ManagedRollout.start(
            target_ids,
            attrs["canary_id"],
            socket.assigns.current_admin,
            pinned
          )
      end

    case result do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(managed_rollout_error: nil)
         |> put_flash(:info, "Обновление запущено")
         |> load()}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(managed_rollout_error: rollout_error(reason))
         |> capture_rollout_preview()}
    end
  end

  def handle_event("managed_rollout", _params, socket), do: {:noreply, socket}

  def handle_event("managed_rollout_resume", %{"id" => id}, socket) do
    case ManagedRollout.resume(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Очередь продолжена") |> load()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Не удалось продолжить: #{inspect(reason)}")}
    end
  end

  def handle_event("managed_rollout_pause", %{"id" => id}, socket) do
    case ManagedRollout.pause(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, "Выдача следующих заданий приостановлена") |> load()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Не удалось приостановить: #{inspect(reason)}")}
    end
  end

  def handle_event("check_images", _params, socket) do
    if socket.assigns.checking_images? do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> assign(checking_images?: true, image_result: nil)
       |> start_async(:check_images, fn -> Images.check() end)}
    end
  end

  defp create_managed(socket, attrs) do
    case ManagedInstances.create(attrs, socket.assigns.current_admin) do
      {:ok, operation, proof} ->
        message =
          if proof,
            do:
              "Ожидаем DNS. TXT _delivest-verification.#{operation.args["site_hostname"]}: #{proof}",
            else: "Создание запущено. Проверьте ход операции в карточке."

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> push_navigate(to: instance_path(operation.instance_id, socket.assigns.search))}

      {:error, reason}
      when reason in [:node_not_found, :node_not_ready, :node_public_address_missing] ->
        socket = load(socket)
        message = "Сервер больше не готов к размещению. Выберите другой сервер."
        {:noreply, assign_create(socket, socket.assigns.create_draft, 4, message)}

      {:error, reason} ->
        draft = socket.assigns.create_draft

        case validate_create_step(3, draft, socket.assigns.ready_nodes) do
          {:error, message} ->
            {:noreply, assign_create(socket, draft, 3, message)}

          {:ok, _} ->
            message =
              case reason do
                :already_registered -> "Этот черновик уже использован. Откройте новый черновик."
                _ -> "Не удалось начать создание франшизы. Попробуйте ещё раз."
              end

            {:noreply, assign(socket, create_error: message)}
        end
    end
  end

  @impl true
  def handle_async(:check_images, {:ok, result}, socket) do
    message = "Проверено образов: #{result.checked}. Ошибок: #{result.errors}."
    {:noreply, socket |> assign(checking_images?: false, image_result: message) |> load()}
  end

  def handle_async(:check_images, {:exit, _reason}, socket) do
    {:noreply,
     assign(socket,
       checking_images?: false,
       image_result: "Не удалось проверить обновления. Попробуйте ещё раз."
     )}
  end

  @impl true
  def handle_info({event, _record}, socket) when event in [:instance_updated, :instance_deleted],
    do: {:noreply, load(socket)}

  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}

  def handle_info({:node_operation_updated, _operation}, socket),
    do: {:noreply, load(socket)}

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket),
    do: {:noreply, load(socket)}

  def handle_info({:rollout_updated, rollout}, socket),
    do: {:noreply, socket |> assign(rollout: rollout) |> load()}

  def handle_info(:tick, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp load(socket) do
    instances = Instances.list_instances()

    managed_release = ManagedCatalog.latest()

    managed_targets =
      case managed_release do
        {:ok, release} ->
          case ManagedRollout.eligible_targets(release) do
            {:ok, targets} -> targets
            _ -> []
          end

        _ ->
          []
      end

    placements = Nodes.active_placements()
    query = socket.assigns.search |> String.trim() |> String.downcase()

    instances =
      Enum.filter(instances, fn instance ->
        query == "" or
          String.contains?(String.downcase(instance.name), query) or
          Enum.any?(
            Map.values(instance.hosts || %{}),
            &(is_binary(&1) and String.contains?(String.downcase(&1), query))
          )
      end)

    versions = Versions.for_instances(instances, placements: placements, catalog: managed_release)
    now = DateTime.utc_now()
    creating = ManagedInstances.active_creation_instance_ids()

    rows =
      instances
      |> Enum.map(fn instance ->
        instance
        |> FranchiseOverview.row(placements[instance.id], versions[instance.id], now)
        |> Map.merge(%{
          health: Health.evaluate(instance, now).level,
          creating?: MapSet.member?(creating, instance.id)
        })
      end)
      |> Enum.sort_by(
        &{FranchiseOverview.state_rank(&1.state), health_rank(&1.health),
         String.downcase(&1.instance.name), &1.instance.id}
      )

    # Keep the initial priority order while live status updates arrive.
    prior = socket.assigns.order
    rows = Enum.sort_by(rows, &Map.get(prior, &1.instance.id, map_size(prior)))
    order = rows |> Enum.with_index() |> Map.new(fn {row, index} -> {row.instance.id, index} end)
    page = socket.assigns.page
    pages = max(1, ceil(length(rows) / page.size))
    number = min(page.page, pages)
    result = Map.merge(page, %{page: number, pages: pages, total: length(rows)})
    rows = Enum.slice(rows, (number - 1) * page.size, page.size)

    socket
    |> assign(
      result: result,
      order: order,
      instance_count: length(instances),
      ready_nodes: Enum.filter(Nodes.list_nodes(), &ready_to_create?/1),
      managed_release: managed_release,
      managed_targets: managed_targets,
      managed_rollout: ManagedRollout.current()
    )
    |> stream(:instances, rows, reset: true, dom_id: &"instance-#{&1.instance.id}")
  end

  defp active_managed_rollout?(%{status: status}), do: status in ["running", "paused"]
  defp active_managed_rollout?(_), do: false

  defp update_status("running"), do: "Выполняется"
  defp update_status("paused"), do: "Приостановлено"
  defp update_status("done"), do: "Завершено"
  defp update_status("pending"), do: "В очереди"
  defp update_status("ok"), do: "Обновлена"
  defp update_status("error"), do: "Ошибка"
  defp update_status(_), do: "Нужна проверка"

  defp selected_rollout_targets(targets, %{"scope" => "all"}), do: targets

  defp selected_rollout_targets(targets, %{"scope" => "selected"} = attrs) do
    ids = Map.get(attrs, "instance_ids", []) |> List.wrap() |> MapSet.new()
    Enum.filter(targets, &MapSet.member?(ids, &1.id))
  end

  defp selected_rollout_targets(_, _), do: []

  defp capture_rollout_preview(socket) do
    assign(socket,
      rollout_preview: %{
        release: socket.assigns.managed_release,
        targets: socket.assigns.managed_targets
      }
    )
  end

  defp rollout_preview_id(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value)) |> Base.url_encode64(padding: false)
  end

  defp rollout_error(:already_running), do: "Обновление уже выполняется или приостановлено."
  defp rollout_error(:release_unavailable), do: "Доступный релиз не найден. Повторите позже."

  defp rollout_error(:release_changed),
    do: "Доступный релиз изменился. Проверьте новую версию и повторите запуск."

  defp rollout_error(:empty_selection), do: "Нет выбранных франшиз для обновления."
  defp rollout_error(:invalid_canary), do: "Выберите контрольную франшизу из целей обновления."

  defp rollout_error(:invalid_selection),
    do: "Состав изменился. Проверьте цели и попробуйте снова."

  defp rollout_error(reason), do: "Не удалось запустить обновление: #{inspect(reason)}"

  defp new_create_draft(id) do
    %{
      "instance_id" => id,
      "name" => "",
      "short_name" => "",
      "site_choice" => "subdomain",
      "site_hostname" => "",
      "dns_mode" => "external",
      "zone" => "",
      "node_id" => ""
    }
  end

  defp reset_create(socket) do
    assign(socket,
      create_draft: nil,
      create_step: nil,
      create_preview: nil,
      create_token: nil,
      create_error: nil,
      create_cancel_confirm?: false
    )
  end

  defp close_create(socket) do
    socket
    |> push_event("franchise-draft-discarded", %{id: socket.assigns.create_draft["instance_id"]})
    |> push_patch(to: list_path(socket.assigns.search), replace: true)
  end

  defp list_path(search, draft \\ nil) do
    params = if search == "", do: %{}, else: %{q: search}
    params = if draft, do: Map.put(params, :draft, draft), else: params
    ~p"/instances?#{params}"
  end

  defp instance_path(id, ""), do: ~p"/instances/#{id}"
  defp instance_path(id, search), do: ~p"/instances/#{id}?#{%{q: search}}"

  defp assign_create(socket, draft, step, message \\ nil) do
    token = Phoenix.Token.sign(socket, @draft_salt, {socket.assigns.current_admin, draft, step})

    preview =
      if step in [2, 3, 5] and
           not (step != 2 and draft["site_choice"] == "custom" and
                  String.trim(draft["site_hostname"]) == "") do
        attrs = if step == 2, do: Map.put(draft, "site_choice", "subdomain"), else: draft

        case ManagedInstances.preview(create_attrs(attrs)) do
          {:ok, preview} -> preview
          _ -> nil
        end
      end

    assign(socket,
      create_draft: draft,
      create_step: step,
      create_token: token,
      create_preview: preview,
      create_error: message
    )
  end

  defp create_attrs(%{"site_choice" => "subdomain"} = draft) do
    Map.merge(draft, %{"site_hostname" => "", "dns_mode" => "regru", "zone" => "delivest.ru"})
  end

  defp create_attrs(draft), do: draft

  defp merge_create_step(draft, step, attrs) when is_map(attrs) do
    allowed =
      case step do
        1 -> ~w(name)
        2 -> ~w(short_name)
        3 -> ~w(site_choice site_hostname dns_mode zone)
        4 -> ~w(node_id)
        5 -> []
      end

    Enum.reduce(Map.take(attrs, allowed), draft, fn
      {key, value}, acc when is_binary(value) -> Map.put(acc, key, value)
      _, acc -> acc
    end)
  end

  defp merge_create_step(draft, _step, _attrs), do: draft

  defp validate_create_step(1, draft, _nodes) do
    name = String.trim(draft["name"])

    if byte_size(name) in 1..255,
      do: {:ok, Map.put(draft, "name", name)},
      else: {:error, "Укажите название франшизы. Максимум 255 байт."}
  end

  defp validate_create_step(2, draft, _nodes) do
    case ManagedInstances.validate_short_name(draft["short_name"]) do
      {:ok, short} ->
        {:ok, Map.put(draft, "short_name", short)}

      {:error, :short_name_taken} ->
        {:error, "Короткое имя уже занято. Выберите другое."}

      {:error, :invalid_short_name} ->
        {:error, "Проверьте короткое имя. #{ManagedInstances.short_name_rules()}"}
    end
  end

  defp validate_create_step(3, draft, _nodes) do
    with true <- draft["site_choice"] in ~w(subdomain custom),
         true <- draft["site_choice"] == "subdomain" or String.trim(draft["site_hostname"]) != "",
         {:ok, _} <- ManagedInstances.preview(create_attrs(draft)) do
      {:ok, draft}
    else
      {:error, fields} -> {:error, fields |> Map.values() |> Enum.join(" ")}
      false -> {:error, "Проверьте адрес витрины и режим DNS."}
    end
  end

  defp validate_create_step(4, draft, nodes) do
    if Enum.any?(nodes, &(&1.id == draft["node_id"] and ready_to_create?(&1))),
      do: {:ok, draft},
      else: {:error, "Выберите сервер, готовый к размещению."}
  end

  defp ready_to_create?(node) do
    Nodes.ready?(node) and not node.maintenance and
      (not is_nil(node.public_ipv4) or not is_nil(node.public_ipv6))
  end

  defp health_rank(:down), do: 0
  defp health_rank(:warning), do: 1
  defp health_rank(:offline), do: 2
  defp health_rank(:unknown), do: 3
  defp health_rank(:stopped), do: 4
  defp health_rank(:maintenance), do: 4
  defp health_rank(:ok), do: 5

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/instances"
    >
      <:action>
        <.button
          id="managed-create-open"
          type="button"
          variant="primary"
          phx-click="open_create"
        >
          <.icon name="plus" class="size-4" /> Создать<span class="hidden sm:inline">франшизу</span>
        </.button>
      </:action>
      <div class="bs-infra-toolbar">
        <.form
          for={to_form(%{"search" => @search})}
          id="instance-search"
          phx-change="search"
          class="bs-franchise-search"
        >
          <.icon name="search" class="size-4" />
          <.input
            type="search"
            id="franchise-search"
            name="search"
            value={@search}
            aria-label="Поиск по названию и домену"
            placeholder="Название или домен"
            class="bs-input"
            phx-debounce="300"
          />
        </.form>

        <div class="flex flex-wrap items-center gap-2">
          <.infrastructure_menu
            id="franchise-actions"
            label="Действия с франшизами"
          >
            <button
              id="managed-rollout-open"
              type="button"
              class="bs-menu-item"
              phx-click="open_managed_rollout"
            >
              <.icon name="refresh-cw" class="size-4" /> Обновить управляемые франшизы
            </button>
            <button
              :if={@instance_count > 0}
              id="check-images"
              type="button"
              class="bs-menu-item"
              phx-click="check_images"
              disabled={@checking_images?}
            >
              <.icon name="search" class="size-4" />
              {if @checking_images?, do: "Проверяем…", else: "Проверить обновления"}
            </button>
          </.infrastructure_menu>
        </div>
      </div>

      <button
        :if={@managed_rollout}
        id="managed-rollout-indicator"
        type="button"
        class="bs-franchise-run bs-link"
        phx-click="open_managed_rollout"
      >
        <.status_badge label={update_status(@managed_rollout.status)} tone={:info} />
        Результаты обновления {@managed_rollout.version}
      </button>

      <.create_wizard
        :if={@create_step}
        step={@create_step}
        draft={@create_draft}
        draft_token={@create_token}
        preview={@create_preview}
        nodes={@ready_nodes}
        error={@create_error}
        confirm_cancel={@create_cancel_confirm?}
      />

      <.infrastructure_dialog
        :if={@managed_rollout_open?}
        id="managed-rollout-dialog"
        title="Обновление франшиз"
        return_focus="franchise-actions"
        close_event="close_managed_rollout"
        request_close
      >
        <.form
          for={to_form(@managed_rollout_draft, as: :managed_rollout)}
          id="managed-rollout-form"
          phx-change="managed_rollout_change"
          phx-submit="managed_rollout"
          class="bs-infra-form"
        >
          <input
            type="hidden"
            name="managed_rollout[release_preview]"
            value={rollout_preview_id(@rollout_preview.release)}
          />
          <input
            type="hidden"
            name="managed_rollout[fleet_preview]"
            value={rollout_preview_id(@rollout_preview.targets |> Enum.map(& &1.id) |> Enum.sort())}
          />
          <p id="managed-rollout-release" class="text-sm">
            Доступный релиз: {case @rollout_preview.release do
              {:ok, release} -> release.version
              _ -> "не найден"
            end}
          </p>
          <.input
            name="managed_rollout[scope]"
            type="select"
            value={@managed_rollout_draft["scope"]}
            label="Состав"
            options={[{"Все управляемые", "all"}, {"Выбрать франшизы", "selected"}]}
          />
          <div
            :if={@managed_rollout_draft["scope"] == "selected"}
            id="managed-rollout-choices"
            class="grid gap-2 sm:grid-cols-2"
          >
            <label :for={instance <- @rollout_preview.targets} class="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                name="managed_rollout[instance_ids][]"
                value={instance.id}
                checked={instance.id in @managed_rollout_draft["instance_ids"]}
                class="size-4 accent-[var(--bs-primary)]"
              />
              {instance.name}
            </label>
          </div>
          <.input
            name="managed_rollout[canary_id]"
            type="select"
            value={@managed_rollout_draft["canary_id"]}
            label="Контрольная франшиза"
            options={
              Enum.map(
                selected_rollout_targets(@rollout_preview.targets, @managed_rollout_draft),
                &{&1.name, &1.id}
              )
            }
            prompt="Выберите франшизу"
            required
          />
          <p class="text-sm bs-infra-muted">
            Сначала обновится контрольная франшиза. Остальные начнут обновляться после её проверки.
          </p>
          <p id="managed-rollout-count" class="text-sm font-medium">
            Целей: {length(selected_rollout_targets(@rollout_preview.targets, @managed_rollout_draft))}
          </p>
          <p
            :if={not match?({:ok, _}, @rollout_preview.release)}
            id="managed-rollout-unavailable"
            class="text-sm bs-infra-muted"
          >
            Доступный релиз не найден.
          </p>
          <p
            :if={@rollout_preview.targets == [] and match?({:ok, _}, @rollout_preview.release)}
            id="managed-rollout-empty"
            class="text-sm bs-infra-muted"
          >
            Нет франшиз, готовых к обновлению.
          </p>
          <p
            :if={
              @managed_rollout_draft["scope"] == "selected" and
                selected_rollout_targets(@rollout_preview.targets, @managed_rollout_draft) == []
            }
            id="managed-rollout-no-selection"
            class="text-sm bs-infra-muted"
          >
            Выберите хотя бы одну франшизу.
          </p>
          <p
            :if={active_managed_rollout?(@managed_rollout)}
            id="managed-rollout-active"
            class="text-sm bs-infra-muted"
          >
            Обновление уже выполняется или приостановлено.
          </p>
          <p
            :if={@managed_rollout_error}
            id="managed-rollout-error"
            role="alert"
            class="bs-alert bs-danger"
          >
            {@managed_rollout_error}
          </p>
          <.button
            type="submit"
            id="managed-rollout-start"
            variant="primary"
            phx-disable-with="Запускаем…"
            disabled={
              @rollout_preview.targets == [] or not match?({:ok, _}, @rollout_preview.release) or
                active_managed_rollout?(@managed_rollout) or
                selected_rollout_targets(@rollout_preview.targets, @managed_rollout_draft) == [] or
                @managed_rollout_draft["canary_id"] not in Enum.map(
                  selected_rollout_targets(@rollout_preview.targets, @managed_rollout_draft),
                  & &1.id
                )
            }
          >Начать обновление</.button>
        </.form>
        <div :if={@managed_rollout} id="managed-rollout-progress" class="bs-infra-divider space-y-2">
          <p>
            Релиз {@managed_rollout.version} · {update_status(@managed_rollout.status)} · {Enum.count(
              @managed_rollout.items,
              &(&1.status == "ok")
            )} из {length(@managed_rollout.items)}.
          </p>
          <p :if={@managed_rollout.paused_reason} class="bs-infra-muted">
            {@managed_rollout.paused_reason}
          </p>
          <.button
            :if={@managed_rollout.status == "running"}
            type="button"
            phx-click="managed_rollout_pause"
            phx-value-id={@managed_rollout.id}
            variant="outline"
          >Приостановить очередь</.button>
          <.button
            :if={@managed_rollout.status == "paused"}
            type="button"
            phx-click="managed_rollout_resume"
            phx-value-id={@managed_rollout.id}
            variant="outline"
          >Продолжить очередь</.button>
          <ul class="space-y-1">
            <li :for={item <- Enum.sort_by(@managed_rollout.items, & &1.position)} class="break-words">
              <.link navigate={instance_path(item.instance_id, @search)} class="bs-link">{item.instance.name}</.link>
              · {update_status(item.status)}<span :if={item.error}> · {item.error}</span>
            </li>
          </ul>
        </div>
      </.infrastructure_dialog>

      <p
        :if={@image_result}
        id="image-check-result"
        role="status"
        class="bs-alert"
      >
        {@image_result}
      </p>

      <div
        :if={@rollout.status != :idle}
        id="rollout"
        class={[
          "bs-alert text-sm",
          @rollout.status in [:failed, :cancelled] && "bs-danger"
        ]}
      >
        <.icon
          :if={@rollout.status == :running}
          name="refresh-cw"
          class="size-4 motion-safe:animate-spin"
        />
        <div>
          <div class="font-semibold">{rollout_title(@rollout)}</div>
          <div class="text-xs">
            Готово: {length(@rollout.done)}<span :if={@rollout.queue != []}>, в очереди: {length(
              @rollout.queue
            )}</span>
          </div>
          <div :if={@rollout.error} class="text-xs whitespace-pre-wrap">{@rollout.error}</div>
        </div>
      </div>

      <div class="bs-infra-card">
        <table
          id="instances"
          class="bs-infra-table bs-franchise-table"
          hidden={@instance_count == 0}
          data-slot="table"
        >
          <thead>
            <tr>
              <th scope="col">Франшиза</th>
              <th scope="col">Сайт</th>
              <th scope="col">Сервер</th>
              <th scope="col">Версия</th>
              <th scope="col">Ссылки</th>
            </tr>
          </thead>
          <tbody id="instance-rows" phx-update="stream">
            <tr :for={{id, row} <- @streams.instances} id={id}>
              <% instance = row.instance %>
              <td>
                <.link navigate={instance_path(instance.id, @search)} class="bs-link font-semibold">
                  {instance.name}
                </.link>
                <p :if={instance.hosts["site"]} class="bs-infra-muted text-xs">
                  {instance.hosts["site"]}
                </p>
              </td>
              <td data-label="Сайт">
                <.site_state row={row} />
                <div
                  :if={row.state != :down and row.health in [:down, :warning, :offline]}
                  id={"problem-#{instance.id}"}
                  class="mt-1"
                >
                  <.health_badge level={row.health} />
                </div>
              </td>
              <td id={"instance-server-#{instance.id}"} data-label="Сервер">
                <.link
                  :if={row.placement}
                  navigate={~p"/nodes/#{row.placement.node_id}"}
                  class="bs-link"
                >{row.placement.node.name}</.link>
                <span
                  :if={!row.placement}
                  title={if instance.transport != "node", do: "Франшиза подключена через Agent"}
                  class="bs-infra-muted"
                >
                  {cond do
                    instance.transport != "node" -> "Вне управления Bastion"
                    row.creating? -> "Размещение готовится"
                    true -> "Сервер не назначен"
                  end}
                </span>
              </td>
              <td data-label="Версия" id={"version-#{instance.id}"}>
                <.version_cell version={row.version} />
              </td>
              <td>
                <div class="flex flex-wrap items-center gap-x-3">
                  <.open_link
                    id={"server-open-#{instance.id}"}
                    host={instance.hosts["api"]}
                    kind="server"
                    instance_name={instance.name}
                    compact
                  />
                  <.open_link
                    id={"client-open-#{instance.id}"}
                    host={instance.hosts["site"]}
                    kind="client"
                    instance_name={instance.name}
                    compact
                  />
                </div>
              </td>
            </tr>
          </tbody>
        </table>
        <.pagination result={@result} id="instances" base="/instances" />
        <p :if={@instance_count == 0} id="instances-empty" class="bs-infra-empty">
          {if @search == "", do: "Франшиз пока нет.", else: "По этому запросу франшизы не найдены."}
        </p>
      </div>
    </Layouts.app>
    """
  end

  defp rollout_title(%{status: :running} = rollout) do
    current = rollout.current && Instances.get_instance(rollout.current)

    phase = if rollout.phase == :verify, do: "ждём, когда ответит", else: "обновляется"
    "Обновление по очереди: #{(current && current.name) || "—"} #{phase}"
  end

  defp rollout_title(%{status: :done}), do: "Обновление по очереди закончено"
  defp rollout_title(%{status: :failed}), do: "Обновление по очереди остановлено"
  defp rollout_title(%{status: :cancelled}), do: "Обновление по очереди отменено"
end
