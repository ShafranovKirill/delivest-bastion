defmodule BastionWeb.DomainLive.Show do
  use BastionWeb, :live_view
  alias Bastion.{Domains, Fleet}
  alias Bastion.Domains.RegRu
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [domain_dns_label: 1, status_badge: 1]

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Domains.get_domain(id) do
      nil ->
        {:ok, push_navigate(socket, to: ~p"/domains")}

      domain ->
        if connected?(socket), do: Process.send_after(self(), :refresh, 15_000)

        {:ok,
         socket
         |> assign(
           page_title: domain.hostname,
           domain: domain,
           proof: nil,
           zone_check: nil,
           zone_revision: 0,
           reserve_feedback: nil,
           binding_feedback: %{},
           zone_configured?: zone_configured?(domain),
           instance_options: instance_options(),
           form:
             to_form(%{"instance_id" => "", "purpose" => "site", "primary" => "false"},
               as: :binding
             )
         )}
    end
  end

  @impl true
  def handle_event("reserve", %{"binding" => attrs}, socket) do
    case Domains.reserve_with_proof(
           socket.assigns.domain.id,
           attrs["instance_id"],
           attrs["purpose"],
           attrs["primary"] == "true"
         ) do
      {:ok, {binding, proof}} ->
        {:noreply,
         socket
         |> assign(proof: {binding.id, proof}, reserve_feedback: nil)
         |> reload()
         |> put_flash(:info, "Адрес зарезервирован")}

      _ ->
        {:noreply,
         assign(socket, :reserve_feedback, {:error, "Адрес уже занят или франшиза не найдена"})}
    end
  end

  def handle_event("prepare", %{"binding-id" => id}, socket) do
    case Domains.request_prepare(id, nil, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply,
         socket |> reload() |> binding_feedback(id, {:info, "Подготовка HTTPS запущена"})}

      {:error, :waiting_dns} ->
        {:noreply, socket |> reload() |> binding_feedback(id, {:info, "Ожидаем DNS"})}

      {:error, reason} ->
        {:noreply,
         socket
         |> reload()
         |> binding_feedback(id, {:error, "Адрес не готов: #{inspect(reason)}"})}
    end
  end

  def handle_event("release", %{"binding-id" => id}, socket) do
    case Domains.request_release(id, socket.assigns.current_admin) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(proof: nil)
         |> binding_feedback(id, nil)
         |> reload()
         |> put_flash(:info, "Освобождение запущено")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Не удалось освободить: #{inspect(reason)}")}
    end
  end

  def handle_event("save_zone_access", %{"zone" => attrs}, socket) do
    case RegRu.save_credentials(
           socket.assigns.domain.zone,
           attrs["username"],
           attrs["password"]
         ) do
      {:ok, _} ->
        {:noreply,
         assign(socket,
           zone_check: {:info, "Доступ к зоне сохранён"},
           zone_configured?: true,
           zone_revision: socket.assigns.zone_revision + 1
         )}

      {:error, _} ->
        {:noreply, assign(socket, :zone_check, {:error, "Не удалось сохранить доступ к зоне"})}
    end
  end

  def handle_event("check_zone_access", _, socket) do
    case RegRu.connection_check(socket.assigns.domain.zone) do
      {:ok, _} ->
        {:noreply,
         assign(
           socket,
           :zone_check,
           {:info, "Чтение, запись и уборка тестовой TXT записи прошли"}
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket, :zone_check, {:error, "Проверка зоны не прошла: #{inspect(reason)}"})}
    end
  end

  defp binding_feedback(socket, id, message) do
    assign(socket, :binding_feedback, Map.put(socket.assigns.binding_feedback, id, message))
  end

  defp reload(socket), do: assign(socket, domain: Domains.get_domain(socket.assigns.domain.id))

  defp zone_configured?(%{dns_mode: "regru", zone: zone}) when is_binary(zone),
    do: RegRu.configured?(zone)

  defp zone_configured?(_), do: false

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, 15_000)
    {:noreply, socket |> reload() |> assign(:instance_options, instance_options())}
  end

  defp instance_options do
    Bastion.Nodes.active_placements()
    |> Map.values()
    |> Enum.filter(&Bastion.Nodes.ready?(&1.node))
    |> Enum.map(fn placement ->
      {"#{placement.instance.name} · #{placement.node.name}", placement.instance_id}
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path={~p"/domains/#{@domain.id}"}
    >
      <div class="bs-infra-page">
        <div
          :if={
            (@domain.state == "free" && @instance_options != []) ||
              (@domain.dns_mode == "regru" && @domain.zone)
          }
          class="bs-infra-toolbar justify-end"
        >
          <div class="flex flex-wrap items-center gap-2">
            <button
              :if={@domain.state == "free" && @instance_options != []}
              id="reserve-domain-open"
              type="button"
              class="bs-button bs-button-primary"
              data-open-dialog="reserve-domain-panel"
            >
              Привязать к франшизе
            </button>
            <button
              :if={@domain.dns_mode == "regru" && @domain.zone}
              id="zone-access-open"
              type="button"
              class="bs-button bs-button-outline"
              data-open-dialog="zone-access"
            >
              Доступ REG.RU
            </button>
          </div>
        </div>

        <section class="bs-infra-card bs-infra-section" aria-label="Состояние домена">
          <dl id="domain-details" class="bs-infra-facts">
            <div :if={@domain.zone}>
              <dt>Зона</dt><dd>{@domain.zone}</dd>
            </div>
            <div :if={@domain.owner}>
              <dt>Владелец</dt><dd>
                {if @domain.owner == "client", do: "Клиент", else: @domain.owner}
              </dd>
            </div>
            <div>
              <dt>DNS</dt><dd>{domain_dns_label(@domain.dns_mode)}</dd>
            </div>
            <div>
              <dt>Состояние</dt><dd><.domain_badge state={@domain.state} /></dd>
            </div>
            <div :if={@domain.dns_mode == "regru" && @domain.zone}>
              <dt>Доступ REG.RU</dt>
              <dd>
                <.status_badge
                  label={
                    if @zone_configured?, do: "Данные доступа сохранены", else: "Требуется настройка"
                  }
                  tone={if @zone_configured?, do: :info, else: :warning}
                />
              </dd>
            </div>
            <div>
              <dt>Последняя проверка</dt><dd>{Fleet.time(@domain.observed_at)}</dd>
            </div>
          </dl>
          <p :if={@domain.failure_reason} class="mt-2 text-sm bs-danger">{@domain.failure_reason}</p>
          <p :if={@domain.next_step} class="mt-1 text-sm bs-infra-muted">{@domain.next_step}</p>
        </section>

        <section class="bs-infra-card" aria-labelledby="bindings-title">
          <h2 id="bindings-title" class="bs-infra-section font-semibold">Привязки</h2>
          <table class="bs-infra-table" data-slot="table">
            <thead>
              <tr>
                <th scope="col">Франшиза</th><th scope="col">Назначение</th><th scope="col">
                  Состояние
                </th><th scope="col"><span class="sr-only">Действия</span></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={binding <- @domain.bindings} id={"binding-#{binding.id}"}>
                <td>
                  <.link
                    :if={binding.instance}
                    navigate={~p"/instances/#{binding.instance_id}"}
                    class="bs-link font-semibold"
                  >{binding.instance.name}</.link>
                  <span :if={!binding.instance} class="break-all">{binding.instance_id}</span>
                  <p :if={binding.failure_reason} class="mt-1 text-xs bs-danger">
                    {binding.failure_reason}
                  </p>
                </td>
                <td data-label="Назначение">
                  {purpose_label(binding.purpose)}
                  <p class="bs-infra-muted text-xs">
                    {if binding.primary, do: "Основной адрес", else: "Дополнительный адрес"}
                  </p>
                </td>
                <td data-label="Состояние"><.domain_badge state={binding.state} /></td>
                <td class="bs-infra-row-actions">
                  <div class="flex flex-wrap items-center justify-end gap-2">
                    <button
                      id={"dns-open-#{binding.id}"}
                      type="button"
                      class="bs-button bs-button-outline"
                      phx-mounted={proof_for(@proof, binding.id) && JS.focus()}
                      data-open-dialog={"dns-panel-#{binding.id}"}
                    >
                      {if proof_for(@proof, binding.id), do: "Инструкция DNS", else: "DNS и HTTPS"}
                    </button>
                    <.infrastructure_menu
                      :if={binding.state != "released"}
                      id={"binding-actions-#{binding.id}"}
                      label="Действия с привязкой"
                    >
                      <button
                        type="button"
                        class="bs-menu-item bs-danger"
                        data-open-dialog={"release-binding-#{binding.id}"}
                      >Освободить адрес</button>
                    </.infrastructure_menu>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
          <p :if={@domain.bindings == []} class="bs-infra-empty">
            {if @instance_options == [],
              do: "Для привязки нужна франшиза на готовом сервере.",
              else: "Привязок пока нет."}
          </p>
        </section>
      </div>

      <.infrastructure_dialog
        :if={@domain.dns_mode == "regru" && @domain.zone}
        id="zone-access"
        title="Доступ к зоне REG.RU"
        description={@domain.zone}
        return_focus="zone-access-open"
      >
        <.form
          for={to_form(%{}, as: :zone)}
          id="zone-credentials"
          phx-submit="save_zone_access"
          class="bs-infra-form"
        >
          <.input name="zone[username]" value="" label="Логин REG.RU" required />
          <.input
            id={"zone_password_#{@zone_revision}"}
            name="zone[password]"
            value=""
            type="password"
            label="Пароль API"
            required
          />
          <div class="bs-infra-actions">
            <button
              id="check-zone"
              type="button"
              class="bs-button bs-button-outline"
              phx-click="check_zone_access"
              phx-disable-with="Проверяем…"
            >
              Проверить подключение
            </button>
            <button class="bs-button bs-button-primary" phx-disable-with="Сохраняем…">Сохранить</button>
          </div>
        </.form>
        <.infrastructure_feedback feedback={@zone_check} />
      </.infrastructure_dialog>

      <.infrastructure_dialog
        :if={@domain.state == "free" && @instance_options != []}
        id="reserve-domain-panel"
        title="Привязать к франшизе"
        return_focus="reserve-domain-open"
      >
        <.form for={@form} id="reserve-domain" phx-submit="reserve" class="bs-infra-form">
          <.input
            field={@form[:instance_id]}
            type="select"
            options={@instance_options}
            prompt="Выберите франшизу"
            label="Франшиза и сервер"
            required
          />
          <.input
            field={@form[:purpose]}
            type="select"
            options={[{"Витрина", "site"}, {"API", "api"}, {"Админка", "admin"}, {"Медиа", "media"}]}
            label="Назначение"
          />
          <.input
            field={@form[:primary]}
            type="select"
            options={[{"Дополнительный", "false"}, {"Основной", "true"}]}
            label="Привязка"
          />
          <div class="bs-infra-actions">
            <button type="button" class="bs-button bs-button-outline" data-close-dialog>Отмена</button>
            <button class="bs-button bs-button-primary" phx-disable-with="Резервируем…">Зарезервировать</button>
          </div>
        </.form>
        <.infrastructure_feedback feedback={@reserve_feedback} />
      </.infrastructure_dialog>

      <.dns_panel
        :for={binding <- @domain.bindings}
        domain={@domain}
        binding={binding}
        proof={proof_for(@proof, binding.id)}
        feedback={@binding_feedback[binding.id]}
      />

      <.infrastructure_confirmation
        :for={binding <- @domain.bindings}
        :if={binding.state != "released"}
        id={"release-binding-#{binding.id}"}
        title={"Освободить #{@domain.hostname}?"}
        description="После освобождения адрес перестанет обслуживать эту франшизу. Bastion удалит DNS-записи, созданные им для этой привязки."
        return_focus={"binding-actions-#{binding.id}"}
      >
        <button
          type="button"
          class="bs-button bs-button-danger"
          phx-click="release"
          phx-value-binding-id={binding.id}
          data-close-dialog
        >Освободить адрес</button>
      </.infrastructure_confirmation>
    </Layouts.app>
    """
  end

  attr :domain, :any, required: true
  attr :binding, :any, required: true
  attr :proof, :string, default: nil
  attr :feedback, :any, default: nil

  defp dns_panel(assigns) do
    ~H"""
    <.infrastructure_dialog
      id={"dns-panel-#{@binding.id}"}
      title="DNS и HTTPS"
      variant="sheet"
      description={@domain.hostname}
      return_focus={"dns-open-#{@binding.id}"}
    >
      <div class="bs-sheet-section">
        <.domain_badge state={@binding.state} />
        <div :if={@proof} id="ownership-proof" class="bs-infra-callout">
          <p>Опубликуйте TXT {@binding.verification_name}.</p>
          <code class="my-2 block select-all break-all">{@proof}</code>
          <p>Значение показано один раз.</p>
        </div>
        <p :if={@binding.verification_name && !@proof}>
          Подтверждение: TXT {@binding.verification_name}
        </p>
        <dl class="grid gap-3">
          <div :for={type <- ~w(A AAAA)} class="bs-infra-callout">
            <dt class="font-semibold">{type} · {@domain.hostname}</dt>
            <dd class="mt-1">Ожидается: {addresses(@binding.expected_records, type)}</dd>
            <dd>Авторитетный DNS: {addresses(@binding.observed_records, type, "authoritative")}</dd>
            <dd>Публичный DNS: {addresses(@binding.observed_records, type, "public")}</dd>
          </div>
        </dl>
        <p>Сертификат до: {Fleet.time(@binding.certificate_expires_at)}</p>
        <p>Проверено: {Fleet.time(@binding.last_checked_at)}</p>
        <p :if={renewal_expiry(@binding, @domain.hostname)}>
          Node сообщает срок действия: {renewal_expiry(@binding, @domain.hostname)}
        </p>
        <p :if={@binding.failure_reason} class="bs-danger">{@binding.failure_reason}</p>
        <p :if={@binding.next_step}>{@binding.next_step}</p>
      </div>
      <button
        :if={@binding.state in ~w(reserved waiting_dns error)}
        type="button"
        class="bs-button bs-button-primary"
        phx-click="prepare"
        phx-value-binding-id={@binding.id}
        phx-disable-with="Проверяем…"
      >
        Проверить и подключить
      </button>
      <.infrastructure_feedback feedback={@feedback} />
    </.infrastructure_dialog>
    """
  end

  defp purpose_label("site"), do: "Витрина"
  defp purpose_label("api"), do: "API"
  defp purpose_label("admin"), do: "Админка"
  defp purpose_label("media"), do: "Медиа"

  defp proof_for({id, proof}, id), do: proof
  defp proof_for(_proof, _id), do: nil

  defp addresses(records, type, source \\ "addresses") do
    values =
      case source do
        "public" -> records["public"] || records["addresses"]
        _ -> records[source]
      end

    values
    |> List.wrap()
    |> Enum.filter(fn value ->
      (String.contains?(value, ":") && type == "AAAA") ||
        (!String.contains?(value, ":") && type == "A")
    end)
    |> case do
      [] -> "—"
      values -> Enum.join(values, ", ")
    end
  end

  defp renewal_expiry(binding, hostname) do
    case Bastion.Nodes.placement_for(binding.instance_id) do
      %{node: node} -> get_in(node.infrastructure, ["renewal", "certificates", hostname])
      _ -> nil
    end
  end
end
