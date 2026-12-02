defmodule BastionWeb.NodeLive.Index do
  use BastionWeb, :live_view

  alias Bastion.Nodes
  alias Bastion.Nodes.SshInstaller
  alias BastionWeb.NodeLive.Status
  import BastionWeb.Shared.Status, only: [status_badge: 1]

  @empty_ssh %{"name" => "", "host" => "", "port" => "22", "login" => "root", "fingerprint" => ""}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Nodes.subscribe()

    {:ok,
     socket
     |> assign(
       page_title: "Серверы",
       registration_token: nil,
       created_node: nil,
       wizard_step: nil,
       ssh: @empty_ssh,
       auth_method: "password",
       credential: nil,
       wizard_error: nil,
       submitting?: false,
       manual_registration?: false
     )
     |> load()}
  end

  @impl true
  def handle_event("open_install", _, socket) do
    {:noreply,
     assign(socket,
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
       registration_token: nil
     )}
  end

  @impl true
  def handle_event("create", %{"node" => %{"name" => name}}, socket) do
    case Nodes.create_node(name) do
      {:ok, node, token} ->
        {:noreply, socket |> assign(created_node: node, registration_token: token) |> load()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Укажите название сервера")}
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

  defp load(socket), do: assign(socket, nodes: Nodes.list_nodes())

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
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/nodes"
    >
      <div class="flex flex-wrap items-center justify-between gap-4">
        <div>
          <p class="text-sm text-base-content/60">
            {length(@nodes)} серверов
          </p>
        </div>
        <button id="open-install-node" type="button" class="btn btn-primary" phx-click="open_install">Подключить сервер</button>
      </div>

      <div
        :if={@wizard_step}
        id="install-node-dialog"
        phx-hook="NodeWizard"
        role="dialog"
        aria-modal="true"
        aria-labelledby="install-title"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4"
        phx-window-keydown="close_install"
        phx-key="Escape"
      >
        <section class="w-full max-w-xl rounded-xl bg-base-100 p-6 shadow-xl">
          <p class="text-sm text-base-content/60">Шаг {@wizard_step} из 4</p>
          <h2 id="install-title" class="mt-1 text-xl font-semibold">{step_title(@wizard_step)}</h2>
          <p :if={@wizard_error} role="alert" class="mt-3 text-sm text-error">{@wizard_error}</p>
          <.form
            :if={@wizard_step < 4}
            for={to_form(%{}, as: :node)}
            id="install-node-step"
            phx-submit="next_install"
            class="mt-5 space-y-4"
          >
            <div :if={@wizard_step == 1} class="space-y-3">
              <.input
                name="node[name]"
                value={@ssh["name"]}
                label="Название сервера"
                required
              />
              <p class="text-xs text-base-content/60">
                Например, «Москва-1». Это название в списках Bastion.
              </p>
              <.input
                name="node[host]"
                value={@ssh["host"]}
                label="IP или имя сервера"
                required
              />
              <p class="text-xs text-base-content/60">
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
              <p class="text-xs text-base-content/60">
                Нужны права на установку пакетов и запуск systemd-службы.
              </p>
              <div class="flex gap-2" role="group" aria-label="Способ входа">
                <button
                  type="button"
                  class={
                    if(@auth_method == "password",
                      do: "btn btn-primary btn-sm",
                      else: "btn btn-ghost btn-sm"
                    )
                  }
                  phx-click="auth_method"
                  phx-value-method="password"
                >По паролю</button>
                <button
                  type="button"
                  class={
                    if(@auth_method == "key",
                      do: "btn btn-primary btn-sm",
                      else: "btn btn-ghost btn-sm"
                    )
                  }
                  phx-click="auth_method"
                  phx-value-method="key"
                >По SSH-ключу</button>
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
              <p class="text-sm text-base-content/70">
                Сверьте отпечаток через доверенную консоль сервера. Если он не совпадёт, подключение остановится.
              </p>
              <code class="block rounded bg-base-200 p-2 text-xs">ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub</code>
              <p class="text-xs text-base-content/60">Пример формата SHA256:…</p>
            </div>
            <div class="flex justify-end gap-2 pt-2">
              <button type="button" class="btn btn-ghost" phx-click="close_install">Отмена</button>
              <button :if={@wizard_step > 1} type="button" class="btn" phx-click="previous_install">Назад</button>
              <button type="submit" class="btn btn-primary">Далее</button>
            </div>
          </.form>
          <div :if={@wizard_step == 4} class="mt-5 space-y-4">
            <dl class="grid grid-cols-2 gap-2 text-sm">
              <dt>Сервер</dt><dd>{@ssh["name"]}</dd>
              <dt>Адрес</dt><dd>{@ssh["host"]}:{@ssh["port"]}</dd>
              <dt>Пользователь</dt><dd>{@ssh["login"]}</dd>
              <dt>Способ входа</dt><dd>{if @auth_method == "key", do: "SSH-ключ", else: "Пароль"}</dd>
              <dt>Отпечаток</dt><dd class="break-all">{@ssh["fingerprint"]}</dd>
            </dl>
            <p class="text-sm text-base-content/70">
              Bastion проверит SSH, установит Node, дождётся регистрации и проверки инфраструктуры.
            </p>
            <div class="flex justify-end gap-2">
              <button type="button" class="btn btn-ghost" phx-click="close_install">Отмена</button>
              <button type="button" class="btn" phx-click="previous_install">Назад</button>
              <button
                id="install-node"
                type="button"
                class="btn btn-primary"
                phx-click="install"
                disabled={@submitting?}
              >Подключить</button>
            </div>
          </div>
        </section>
      </div>

      <div class="overflow-x-auto rounded-xl border border-base-300 bg-base-100">
        <table class="table" id="nodes">
          <thead>
            <tr>
              <th>Сервер</th><th>Установка</th><th>Связь</th><th>Готовность</th><th>Версия Node</th><th>
                Последняя связь
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={node <- @nodes} id={"node-#{node.id}"}>
              <td>
                <.link navigate={~p"/nodes/#{node.id}"} class="link font-semibold">{node.name}</.link>
              </td>
              <td>
                <.status_badge
                  label={Status.install_label(node)}
                  tone={Status.tone(Status.install_label(node))}
                />
              </td>
              <td>
                <.status_badge
                  label={Status.connection_label(node)}
                  tone={Status.tone(Status.connection_label(node))}
                />
              </td>
              <td>
                <.status_badge
                  label={Status.readiness_label(node)}
                  tone={Status.tone(Status.readiness_label(node))}
                />
              </td>
              <td>{node.version || "—"}</td>
              <td>{format_time(node.last_seen_at)}</td>
            </tr>
          </tbody>
        </table>
        <p :if={@nodes == []} class="p-5 text-base-content/60">Серверы пока не добавлены.</p>
      </div>
      <section class="mt-5 rounded-xl border border-base-300 bg-base-100 p-5">
        <button
          id="toggle-manual-registration"
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="toggle_manual"
        >Дополнительные действия</button>
        <div :if={@manual_registration?} id="manual-registration" class="mt-4 space-y-3">
          <h2 class="font-semibold">Создать токен ручной регистрации</h2>
          <p class="text-sm text-base-content/70">
            Для ручной установки Delivest Node на стенде. Токен показан один раз. Введите его при запуске Node на сервере.
          </p>
          <.form for={%{}} as={:node} phx-submit="create" class="flex flex-wrap gap-2">
            <.input name="node[name]" value="" label="Название сервера" required />
            <button class="btn btn-primary self-end">Создать токен</button>
          </.form>
          <div :if={@registration_token} class="alert alert-info block break-all" role="status">
            <strong>Токен регистрации для {@created_node.name}</strong>
            <code class="mt-2 block select-all">{@registration_token}</code>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp step_title(1), do: "Как назвать сервер и где он доступен?"
  defp step_title(2), do: "Как войти на сервер?"
  defp step_title(3), do: "Как проверить, что это ваш сервер?"
  defp step_title(4), do: "Подключить сервер?"

  defp format_time(nil), do: "Нет данных"
  defp format_time(at), do: Calendar.strftime(at, "%d.%m.%Y %H:%M UTC")
end
