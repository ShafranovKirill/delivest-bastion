defmodule BastionWeb.InstanceLive.Move do
  use BastionWeb, :live_view

  import BastionWeb.InstanceLive.Components, only: [datetime: 1]
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  alias Bastion.{Instances, ManagedMove, Nodes}

  @modes [{"Плановый", "planned"}, {"Аварийный", "disaster"}]
  @initial_move %{"mode" => "planned"}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Nodes.subscribe()
      Nodes.subscribe_operation_updates()
      Instances.subscribe()
      :timer.send_interval(:timer.seconds(15), :refresh)
    end

    {:ok,
     socket
     |> assign(
       page_title: "Перенос франшизы",
       instance_id: id,
       search: "",
       move_form: to_form(@initial_move, as: :move),
       cancellation_form: to_form(%{}, as: :cancellation),
       feedback: nil,
       modes: @modes
     )
     |> load()}
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, assign(socket, :search, params["q"] || "")}

  @impl true
  def handle_event("change_move", %{"move" => attrs}, socket) do
    {:noreply, assign(socket, move_form: to_form(attrs, as: :move), feedback: nil)}
  end

  def handle_event("change_cancellation", %{"cancellation" => attrs}, socket) do
    {:noreply, assign(socket, :cancellation_form, to_form(attrs, as: :cancellation))}
  end

  def handle_event("reserve", %{"move" => attrs}, %{assigns: %{move: nil}} = socket) do
    port =
      case Integer.parse(attrs["port"] || "") do
        {value, ""} -> value
        _ -> 0
      end

    result =
      ManagedMove.reserve(
        socket.assigns.instance_id,
        attrs["node_id"],
        port,
        attrs["mode"],
        attrs["evidence"],
        socket.assigns.current_admin
      )

    case result do
      {:ok, _} ->
        {:noreply, socket |> assign(feedback: nil) |> load()}

      {:error, reason} ->
        {:noreply,
         assign(socket, move_form: to_form(attrs, as: :move), feedback: {:error, error(reason)})}
    end
  end

  def handle_event("confirm", %{"operation" => id}, %{assigns: %{move: %{id: id}}} = socket) do
    case ManagedMove.confirm(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply, socket |> assign(feedback: nil) |> load()}

      {:error, reason} ->
        {:noreply, socket |> reload_with_error(reason)}
    end
  end

  def handle_event(
        "cancel",
        %{"operation" => id, "cancellation" => attrs},
        %{assigns: %{move: %{id: id}}} = socket
      ) do
    case ManagedMove.cancel(
           id,
           socket.assigns.current_admin,
           attrs["confirmation"],
           attrs["evidence"]
         ) do
      {:ok, _} ->
        {:noreply, socket |> assign(feedback: nil) |> load()}

      {:error, reason} ->
        {:noreply, socket |> reload_with_error(reason)}
    end
  end

  def handle_event(event, _, socket) when event in ["confirm", "cancel", "reserve"],
    do: {:noreply, reload_with_error(socket, :placement_changed)}

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, load(socket)}
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}

  def handle_info(
        {:node_operation_updated, %{instance_id: id}},
        %{assigns: %{instance_id: id}} = socket
      ),
      do: {:noreply, load(socket)}

  def handle_info({:instance_deleted, %{id: id}}, %{assigns: %{instance_id: id}} = socket),
    do: {:noreply, push_navigate(socket, to: ~p"/instances")}

  def handle_info(_, socket), do: {:noreply, socket}

  defp load(socket) do
    id = socket.assigns.instance_id

    with %{transport: "node"} = instance <- Instances.get_instance(id),
         %Nodes.Placement{} = source <- Nodes.placement_for(id) do
      move = ManagedMove.pending(id)
      instructions = if move, do: ManagedMove.instructions(move)

      socket
      |> reset_cancellation_if_changed(move)
      |> assign(
        instance: instance,
        source: source,
        move: move,
        instructions: instructions,
        last_attempt: if(!move, do: ManagedMove.last_attempt(id)),
        targets:
          Enum.filter(
            Nodes.list_nodes(),
            &(&1.id != source.node_id and Nodes.ready?(&1) and not &1.maintenance)
          )
      )
    else
      _ -> push_navigate(socket, to: ~p"/instances")
    end
  end

  defp reset_cancellation_if_changed(%{assigns: %{move: %{id: id}}} = socket, %{id: id}),
    do: socket

  defp reset_cancellation_if_changed(socket, _move),
    do: assign(socket, :cancellation_form, to_form(%{}, as: :cancellation))

  defp reload_with_error(socket, reason),
    do: socket |> load() |> assign(:feedback, {:error, error(reason)})

  defp error(:target_not_ready),
    do: "Ожидаем свежий heartbeat целевого сервера и готовность восстановленной установки."

  defp error(:destination_public_check_failed),
    do:
      "Публичная проверка не прошла. Проверьте DNS и HTTPS витрины, API и файлов на целевом сервере."

  defp error(:confirmation_required),
    do: "Опишите, как проверили удаление и изоляцию целевой установки. Минимум 10 символов."

  defp error(:target_already_observed),
    do: "Целевая установка уже отчиталась. Отмена резервирования недоступна."

  defp error(:target_unavailable),
    do: "Целевой сервер недоступен или на обслуживании. Выберите другой сервер."

  defp error(:target_resources_reserved), do: "Порт или ресурсы уже зарезервированы."
  defp error(:busy), do: "У франшизы уже есть незавершённая операция."
  defp error(:snapshot_missing), do: "Создайте полную резервную копию."
  defp error(:snapshot_unverified), do: "Архив ещё не прошёл проверку целостности."

  defp error(:placement_changed),
    do: "Размещение изменилось. Проверьте текущее состояние и повторите действие."

  defp error(reason), do: "Перенос не выполнен · #{inspect(reason)}"

  defp card_path(id, search, tab) do
    params = %{tab: tab}
    params = if search == "", do: params, else: Map.put(params, :q, search)
    ~p"/instances/#{id}?#{params}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path={~p"/instances/#{@instance.id}/move"}
      section_path={if @search == "", do: ~p"/instances", else: ~p"/instances?#{%{q: @search}}"}
      breadcrumbs={[%{path: card_path(@instance.id, @search, "placement"), label: @instance.name}]}
    >
      <.action_confirmation />
      <div class="bs-infra-page">
        <section class="bs-infra-card bs-infra-section space-y-3">
          <div class="bs-infra-toolbar">
            <h2 class="font-semibold">{@instance.name}</h2>
            <.link
              navigate={card_path(@instance.id, @search, "placement")}
              class="bs-button bs-button-outline"
            >
              К размещению
            </.link>
          </div>
          <dl class="bs-infra-facts">
            <div>
              <dt>{if @move, do: "Исходное размещение", else: "Текущее размещение"}</dt>
              <dd>{@source.node.name} · ревизия {@source.revision} · порт {@source.gateway_port}</dd>
            </div>
            <div :if={@instructions}>
              <dt>Целевое размещение</dt>
              <dd>
                {@instructions.target.node.name} · ревизия {@instructions.target.revision} · порт {@instructions.target.gateway_port}
              </dd>
            </div>
          </dl>
        </section>

        <ol class="bs-move-steps" aria-label="Этапы переноса">
          <li aria-current={if !@move, do: "step"}>Резервирование</li>
          <li aria-current={if @move, do: "step"}>Подготовка и переключение</li>
        </ol>
        <.infrastructure_feedback feedback={@feedback} />
        <section
          :if={!@move && @last_attempt}
          id="move-result"
          class="bs-infra-callout bs-infra-toolbar"
        >
          <div class="space-y-1">
            <.status_badge
              label={
                if @last_attempt.status == "ok",
                  do: "Перенос завершён",
                  else: "Резервирование отменено"
              }
              tone={if @last_attempt.status == "ok", do: :success, else: :muted}
            />
            <p class="bs-infra-muted text-xs">
              Последняя операция · {datetime(@last_attempt.finished_at)}
            </p>
          </div>
          <.link navigate={card_path(@instance.id, @search, "history")} class="bs-link text-sm">История операций</.link>
        </section>

        <section :if={!@move} class="bs-infra-card bs-infra-section">
          <h2 class="font-semibold">Зарезервировать размещение</h2>
          <p :if={@targets == []} id="move-no-targets" class="bs-infra-muted mt-2 text-sm">
            Сейчас нет другого готового сервера.
          </p>
          <.form
            for={@move_form}
            id="move-form"
            phx-change="change_move"
            phx-submit="reserve"
            class="bs-infra-form max-w-xl"
          >
            <.input field={@move_form[:mode]} type="select" label="Сценарий" options={@modes} />
            <p class="bs-infra-muted text-sm">
              {if @move_form[:mode].value == "disaster",
                do: "Подтвердите внешнюю изоляцию недоступного источника.",
                else: "Сначала остановите источник и создайте полную копию после остановки."}
            </p>
            <.input
              field={@move_form[:node_id]}
              type="select"
              label="Целевой сервер"
              options={Enum.map(@targets, &{&1.name, &1.id})}
              prompt="Выберите сервер"
              required
            />
            <.input
              field={@move_form[:port]}
              type="number"
              label="Свободный loopback-порт gateway"
              min="1024"
              max="65535"
              required
            />
            <.input
              :if={@move_form[:mode].value == "disaster"}
              field={@move_form[:evidence]}
              type="textarea"
              label="Подтверждение внешней изоляции источника"
              required
            />
            <div class="bs-infra-actions">
              <button
                id="move-reserve"
                type="submit"
                class="bs-button bs-button-primary"
                disabled={@targets == []}
                phx-disable-with="Резервируем…"
              >
                Зарезервировать
              </button>
            </div>
          </.form>
        </section>

        <section :if={@move} id="move-progress" class="bs-infra-card bs-infra-section space-y-3">
          <div class="bs-infra-toolbar">
            <h2 class="font-semibold">Подготовка размещения</h2>
            <.status_badge label="Ожидает переключения" tone={:warning} />
          </div>
          <p class="bs-infra-muted text-sm">
            Восстановите архив на целевом сервере и подготовьте маршруты. Перед переключением Bastion проверит свежесть heartbeat, DNS и HTTPS.
          </p>
          <dl class="bs-infra-facts">
            <div>
              <dt>Архив</dt><dd class="break-all">{@instructions.snapshot_id}</dd>
            </div>
            <div>
              <dt>SHA-256</dt><dd class="break-all font-mono text-xs">
                {@instructions.snapshot_sha256}
              </dd>
            </div>
          </dl>
          <div class="bs-infra-toolbar">
            <div class="flex flex-wrap gap-2">
              <.link
                href={~p"/backups/snapshots/#{@instructions.snapshot_id}/download"}
                class="bs-button bs-button-outline"
              >
                Скачать архив
              </.link>
              <button
                id="move-instructions-open"
                type="button"
                class="bs-button bs-button-outline"
                data-open-dialog="move-instructions"
              >
                Команды подготовки
              </button>
            </div>
            <div class="flex flex-wrap items-center gap-2">
              <button
                id="move-confirm"
                type="button"
                phx-click="confirm"
                phx-value-operation={@move.id}
                data-action-key={@move.id}
                phx-disable-with="Проверяем…"
                class="bs-button bs-button-primary"
                data-action-confirm={"Проверить и переключить франшизу на #{@instructions.target.node.name}?"}
              >Проверить и активировать</button>
              <.infrastructure_menu id="move-actions" label="Действия с переносом">
                <button
                  type="button"
                  class="bs-menu-item bs-danger"
                  data-open-dialog="move-cancellation"
                >
                  Отменить резервирование
                </button>
              </.infrastructure_menu>
            </div>
          </div>
          <.infrastructure_dialog
            id="move-instructions"
            title="Команды подготовки"
            return_focus="move-instructions-open"
            variant="sheet"
          >
            <ol class="bs-sheet-section list-decimal pl-4 space-y-3 text-sm">
              <li>
                <p>Скачайте архив. На целевом сервере укажите локальный путь к нему.</p>
                <pre class="bs-technical-output"><code>python3 priv/stage-placement-transfer.py --archive /path/to/archive.tar.gz --sha256 {@instructions.snapshot_sha256} --instance-id {@instance.id} --revision {@instructions.target.revision} --gateway-port {@instructions.target.gateway_port} --operation-id {@move.id}</code></pre>
              </li>
              <li>
                <p>Зарегистрируйте проект со значением registration_base64 из вывода скрипта.</p>
                <pre class="bs-technical-output"><code>bin/delivest_node rpc 'DelivestNode.CLI.register_base64("&lt;registration_base64&gt;")'</code></pre>
              </li>
              <li>
                <p>
                  Изолируйте источник, направьте DNS на целевой IP, запустите проект и подготовьте маршруты.
                </p>
                <pre class="bs-technical-output"><code>bin/delivest_node rpc 'DelivestNode.Transfer.prepare_base64("{@instructions.prepare_base64}")'</code></pre>
              </li>
            </ol>
          </.infrastructure_dialog>
          <.infrastructure_dialog
            id="move-cancellation"
            title="Отмена резервирования"
            description="Перед отменой удалите и изолируйте целевую установку."
            return_focus="move-actions"
          >
            <.infrastructure_feedback feedback={@feedback} />
            <.form
              for={@cancellation_form}
              id="move-cancel-form"
              phx-change="change_cancellation"
              phx-submit="cancel"
              class="bs-infra-form"
            >
              <input type="hidden" name="operation" value={@move.id} />
              <input
                type="hidden"
                name="cancellation[confirmation]"
                value="target_removed_and_fenced"
              />
              <.input
                field={@cancellation_form[:evidence]}
                type="textarea"
                label="Как проверили удаление и изоляцию целевой установки"
                required
                minlength="10"
              />
              <div class="bs-infra-actions">
                <button type="button" class="bs-button bs-button-outline" data-close-dialog>Закрыть</button>
                <button
                  id="move-cancel"
                  type="submit"
                  class="bs-button bs-button-danger"
                  phx-disable-with="Отменяем…"
                  data-action-key={@move.id}
                  data-action-confirm="Подтвердить удаление и изоляцию целевой установки и отменить резервирование?"
                >Отменить резервирование</button>
              </div>
            </.form>
          </.infrastructure_dialog>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
