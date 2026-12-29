defmodule BastionWeb.NodeLive.Index do
  use BastionWeb, :live_view

  alias BastionWeb.Shared.Page
  alias Bastion.{Fleet, Nodes}
  alias Bastion.Nodes.SshInstaller
  alias BastionWeb.NodeLive.Status
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @empty_ssh %{"name" => "", "host" => "", "port" => "22", "login" => "root", "fingerprint" => ""}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Nodes.subscribe()
      Process.send_after(self(), :refresh_resources, 15_000)
    end

    {:ok,
     socket
     |> assign(
       page_title: "Ноды",
       registration_token: nil,
       created_node: nil,
       wizard_step: nil,
       ssh: @empty_ssh,
       auth_method: "password",
       credential: nil,
       wizard_error: nil,
       submitting?: false,
       manual_registration?: false,
       manual_error: nil
     )
     |> load()}
  end

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, assign(socket, listing: Page.params(params), base: ~p"/nodes")}

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"] do
    path = Page.change(socket.assigns.base, socket.assigns.listing, event, params)
    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  def handle_event("open_install", _, socket) do
    {:noreply,
     assign(socket,
       manual_registration?: false,
       registration_token: nil,
       wizard_step: 1,
       ssh: @empty_ssh,
       auth_method: "password",
       credential: nil,
       wizard_error: nil,
       submitting?: false
     )}
  end

  def handle_event("close_install", _, socket) do
    {:noreply, assign(socket, wizard_step: nil, credential: nil, wizard_error: nil)}
  end

  def handle_event("auth_method", %{"method" => method}, socket)
      when method in ~w(password key) and socket.assigns.wizard_step == 2 do
    {:noreply, assign(socket, auth_method: method, credential: nil, wizard_error: nil)}
  end

  def handle_event("auth_method", _, socket), do: {:noreply, socket}

  def handle_event("next_install", %{"node" => attrs}, socket)
      when socket.assigns.wizard_step in 1..3 do
    step = socket.assigns.wizard_step
    ssh = Map.merge(socket.assigns.ssh, Map.take(attrs, ~w(name host port login fingerprint)))

    case validate_step(step, ssh, socket.assigns.auth_method, attrs, socket.assigns.credential) do
      {:ok, credential} ->
        {:noreply,
         assign(socket,
           ssh: ssh,
           credential: credential,
           wizard_step: min(step + 1, 4),
           wizard_error: nil
         )}

      {:error, reason} ->
        {:noreply, assign(socket, ssh: ssh, wizard_error: reason)}
    end
  end

  def handle_event("next_install", _, socket), do: {:noreply, socket}

  def handle_event("previous_install", _, socket)
      when socket.assigns.wizard_step in 2..4 do
    {:noreply,
     assign(socket, wizard_step: max(socket.assigns.wizard_step - 1, 1), wizard_error: nil)}
  end

  def handle_event("previous_install", _, socket), do: {:noreply, socket}

  def handle_event("toggle_manual", _, socket) do
    {:noreply,
     assign(socket,
       manual_registration?: !socket.assigns.manual_registration?,
       registration_token: nil,
       manual_error: nil
     )}
  end

  def handle_event("close_manual", _, socket) do
    {:noreply, assign(socket, manual_registration?: false, registration_token: nil)}
  end

  @impl true
  def handle_event("create", %{"node" => %{"name" => name}}, socket) do
    case Nodes.create_node(name) do
      {:ok, node, token} ->
        {:noreply,
         socket
         |> assign(created_node: node, registration_token: token, manual_error: nil)
         |> load()}

      {:error, _} ->
        {:noreply, assign(socket, :manual_error, {:error, "Укажите название сервера"})}
    end
  end

  def handle_event("install", _, %{assigns: %{submitting?: true}} = socket),
    do: {:noreply, socket}

  def handle_event("install", _, %{assigns: %{wizard_step: 4, credential: credential}} = socket)
      when is_binary(credential) and credential != "" do
    attrs =
      socket.assigns.ssh
      |> Map.put(
        if(socket.assigns.auth_method == "key", do: "private_key", else: "password"),
        socket.assigns.credential
      )

    case Nodes.start_install(attrs["name"], attrs) do
      {:ok, node, _operation} ->
        {:noreply,
         socket
         |> assign(credential: nil, submitting?: true)
         |> push_navigate(to: ~p"/nodes/#{node.id}")}

      {:error, _reason} ->
        {:noreply,
         assign(socket,
           credential: nil,
           wizard_step: 2,
           wizard_error:
             "Не удалось начать подключение. Проверьте адрес и данные входа и попробуйте снова."
         )}
    end
  end

  def handle_event("install", _, socket), do: {:noreply, socket}

  @impl true
  def handle_info(:nodes_updated, socket), do: {:noreply, load(socket)}

  def handle_info(:refresh_resources, socket) do
    Process.send_after(self(), :refresh_resources, 15_000)
    {:noreply, load(socket)}
  end

  defp load(socket) do
    rows =
      Enum.map(Nodes.list_nodes(), fn node ->
        {node, Status.connection_label(node), Status.readiness_label(node),
         Fleet.node_resources(node)}
      end)

    assign(socket, :rows, rows)
  end

  defp validate_step(1, ssh, _method, _attrs, credential) do
    params =
      Map.merge(ssh, %{
        "fingerprint" => "SHA256:" <> String.duplicate("A", 43),
        "password" => "temporary"
      })

    cond do
      not is_binary(ssh["name"]) or String.trim(ssh["name"]) == "" ->
        {:error, "Введите название сервера"}

      match?({:ok, _}, SshInstaller.validate(params)) ->
        {:ok, credential}

      true ->
        {:error, "Проверьте адрес сервера и SSH-порт"}
    end
  end

  defp validate_step(2, ssh, method, attrs, old_credential) do
    credential = attrs[if(method == "key", do: "private_key", else: "password")] || ""
    credential = if credential == "", do: old_credential, else: credential

    cond do
      ssh["login"] == "" ->
        {:error, "Введите SSH-пользователя"}

      not is_binary(credential) or String.trim(credential) == "" ->
        {:error, "Введите пароль или приватный ключ"}

      true ->
        {:ok, credential}
    end
  end

  defp validate_step(3, ssh, method, _attrs, credential) do
    secret =
      if method == "key", do: %{"private_key" => credential}, else: %{"password" => credential}

    case SshInstaller.validate(Map.merge(ssh, secret)) do
      {:ok, _} -> {:ok, credential}
      _ -> {:error, "Проверьте SSH-пользователя и отпечаток Ed25519 в формате SHA256:…"}
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :result,
        Page.select(assigns.rows, assigns.listing, fn {node, _, _, _} -> {node.name, node.id} end)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/nodes"
    >
      <:action>
        <.button
          id="open-install-node"
          type="button"
          variant="primary"
          phx-click="open_install"
        >
          <.icon name="plus" class="size-4" /> Подключить<span class="hidden sm:inline">сервер</span>
        </.button>
      </:action>
      <div class="bs-infra-toolbar">
        <p class="bs-infra-muted text-sm">Всего: {length(@rows)}</p>
        <div class="flex items-center gap-2">
          <.button
            id="toggle-manual-registration"
            type="button"
            variant="icon"
            phx-click="toggle_manual"
            aria-label="Ручная регистрация"
            title="Ручная регистрация"
          >
            <.icon name="ellipsis" class="size-4" />
          </.button>
        </div>
      </div>

      <.infrastructure_dialog
        :if={@wizard_step}
        id="install-node-dialog"
        title="Подключить сервер"
        return_focus="open-install-node"
        close_event="close_install"
      >
        <p class="text-sm bs-infra-muted">Шаг {@wizard_step} из 4</p>
        <h3 data-dialog-step={@wizard_step} tabindex="-1" class="mt-1 font-semibold">
          {step_title(@wizard_step)}
        </h3>
        <p :if={@wizard_error} role="alert" class="mt-3 text-sm bs-danger">{@wizard_error}</p>
        <.form
          :if={@wizard_step < 4}
          for={to_form(%{}, as: :node)}
          id="install-node-step"
          phx-submit="next_install"
          class="bs-infra-form"
        >
          <div :if={@wizard_step == 1} class="space-y-3">
            <.input
              name="node[name]"
              value={@ssh["name"]}
              label="Название сервера"
              required
            />
            <p class="text-xs bs-infra-muted">
              Например, «Москва-1». Это название в списках Bastion.
            </p>
            <.input
              name="node[host]"
              value={@ssh["host"]}
              label="IP или имя сервера"
              required
            />
            <p class="text-xs bs-infra-muted">
              Например, node1.example.com. Bastion установит Node по SSH.
            </p>
            <.input
              name="node[port]"
              value={@ssh["port"]}
              type="number"
              label="SSH-порт"
              required
            />
          </div>
          <div :if={@wizard_step == 2} class="space-y-3">
            <.input
              name="node[login]"
              value={@ssh["login"]}
              label="SSH-пользователь"
              required
            />
            <p class="text-xs bs-infra-muted">
              Нужны права на установку пакетов и запуск systemd-службы.
            </p>
            <div class="flex flex-wrap gap-2" role="group" aria-label="Способ входа">
              <.button
                type="button"
                variant={
                  if(@auth_method == "password",
                    do: "primary",
                    else: "outline"
                  )
                }
                aria-pressed={@auth_method == "password"}
                phx-click="auth_method"
                phx-value-method="password"
              >По паролю</.button>
              <.button
                type="button"
                variant={
                  if(@auth_method == "key",
                    do: "primary",
                    else: "outline"
                  )
                }
                aria-pressed={@auth_method == "key"}
                phx-click="auth_method"
                phx-value-method="key"
              >По SSH-ключу</.button>
            </div>
            <.input
              :if={@auth_method == "password"}
              name="node[password]"
              value=""
              type="password"
              label="SSH-пароль"
            />
            <.input
              :if={@auth_method == "key"}
              name="node[private_key]"
              value=""
              type="textarea"
              label="Приватный SSH-ключ"
            />
          </div>
          <div :if={@wizard_step == 3} class="space-y-3">
            <.input
              name="node[fingerprint]"
              value={@ssh["fingerprint"]}
              label="Отпечаток ключа сервера Ed25519"
              required
            />
            <p class="text-sm bs-infra-muted">
              Сверьте отпечаток через доверенную консоль сервера. Если он не совпадёт, подключение остановится.
            </p>
            <code class="block bs-infra-callout block text-xs">ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub</code>
            <p class="text-xs bs-infra-muted">Пример формата SHA256:…</p>
          </div>
          <div class="bs-infra-actions">
            <.button type="button" variant="outline" phx-click="close_install">Отмена</.button>
            <.button
              :if={@wizard_step > 1}
              type="button"
              variant="outline"
              phx-click="previous_install"
            >Назад</.button>
            <.button
              type="submit"
              variant="primary"
              phx-disable-with="Проверяем…"
            >Далее</.button>
          </div>
        </.form>
        <div :if={@wizard_step == 4} class="bs-infra-form">
          <dl class="grid grid-cols-2 gap-2 text-sm">
            <dt>Сервер</dt><dd>{@ssh["name"]}</dd>
            <dt>Адрес</dt><dd>{@ssh["host"]}:{@ssh["port"]}</dd>
            <dt>Пользователь</dt><dd>{@ssh["login"]}</dd>
            <dt>Способ входа</dt><dd>{if @auth_method == "key", do: "SSH-ключ", else: "Пароль"}</dd>
            <dt>Отпечаток</dt><dd class="break-all">{@ssh["fingerprint"]}</dd>
          </dl>
          <p class="text-sm bs-infra-muted">
            Bastion проверит SSH, установит Node, дождётся регистрации и проверки инфраструктуры.
          </p>
          <div class="bs-infra-actions">
            <.button type="button" variant="outline" phx-click="close_install">Отмена</.button>
            <.button type="button" variant="outline" phx-click="previous_install">Назад</.button>
            <.button
              id="install-node"
              type="button"
              variant="primary"
              phx-click="install"
              phx-disable-with="Подключаем…"
              disabled={@submitting?}
            >Подключить</.button>
          </div>
        </div>
      </.infrastructure_dialog>

      <div class="bs-infra-card">
        <.data_table
          id="nodes"
          base={@base}
          result={@result}
          empty="Ноды пока не добавлены."
        >
          <:heading>
            <th scope="col">Сервер</th>
            <th scope="col">Связь и готовность</th>
            <th scope="col">Ресурсы</th>
            <th scope="col">Установка</th>
          </:heading><:row :let={items}>
            <tr :for={{node, connection, readiness, resources} <- items} id={"node-#{node.id}"}>
              <td>
                <.link navigate={~p"/nodes/#{node.id}"} class="bs-link font-semibold">{node.name}</.link>
                <p :if={node.version} class="bs-infra-muted text-xs">Node {node.version}</p>
              </td>
              <td data-label="Связь и готовность">
                <div class="flex flex-wrap gap-1">
                  <.status_badge
                    label={connection}
                    tone={Status.tone(connection)}
                  />
                  <.status_badge
                    label={readiness}
                    tone={Status.tone(readiness)}
                  />
                </div>
                <.status_badge
                  :if={node.maintenance}
                  class="mt-1"
                  label="Обслуживание"
                  tone={:warning}
                />
                <p class="bs-infra-muted mt-1 text-xs" title="Последняя связь">
                  {Fleet.time(node.last_seen_at)}
                </p>
              </td>
              <td data-label="Ресурсы">
                <p :if={resources.fresh} class="tabular-nums text-xs">
                  CPU {if is_number(resources.cpu), do: "#{round(resources.cpu)}%", else: "—"} ·
                  RAM {Fleet.capacity(resources.ram)} · Диск {Fleet.capacity(resources.disk)}
                </p>
                <p :if={node.sampled_at} class="bs-infra-muted text-xs">
                  Замер {Fleet.time(node.sampled_at)}
                </p>
                <p :for={warning <- resources.warnings} class="text-warning text-xs">{warning}</p>
              </td>
              <td data-label="Установка">
                <.status_badge
                  label={Status.install_label(node)}
                  tone={Status.tone(Status.install_label(node))}
                />
                <.link
                  :if={node.install_status not in ~w(not_started ready)}
                  navigate={~p"/nodes/#{node.id}"}
                  class="bs-link block text-xs"
                >
                  Открыть результат
                </.link>
              </td>
            </tr>
          </:row>
        </.data_table>
      </div>

      <.infrastructure_dialog
        :if={@manual_registration?}
        id="manual-registration"
        title="Ручная регистрация"
        description="Создайте токен и введите его при первом запуске Delivest Node. Токен показан один раз."
        return_focus="toggle-manual-registration"
        close_event="close_manual"
      >
        <.form for={%{}} as={:node} id="manual-node-form" phx-submit="create" class="bs-infra-form">
          <.input name="node[name]" value="" label="Название сервера" required />
          <div class="bs-infra-actions">
            <.button type="submit" variant="primary" phx-disable-with="Создаём…">Создать токен</.button>
          </div>
        </.form>
        <.infrastructure_feedback feedback={@manual_error} />
        <div :if={@registration_token} class="bs-infra-callout" role="status">
          <strong>Токен регистрации для {@created_node.name}</strong>
          <code class="mt-2 block select-all break-all">{@registration_token}</code>
        </div>
      </.infrastructure_dialog>
    </Layouts.app>
    """
  end

  defp step_title(1), do: "Как назвать сервер и где он доступен?"
  defp step_title(2), do: "Как войти на сервер?"
  defp step_title(3), do: "Как проверить, что это ваш сервер?"
  defp step_title(4), do: "Подключить сервер?"
end
