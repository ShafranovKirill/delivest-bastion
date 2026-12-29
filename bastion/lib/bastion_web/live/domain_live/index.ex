defmodule BastionWeb.DomainLive.Index do
  use BastionWeb, :live_view
  alias Bastion.Domains
  alias BastionWeb.Shared.Page
  alias Bastion.Domains.Domain
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [domain_dns_label: 1]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Домены",
       show_create?: false,
       form: new_domain_form()
     )}
  end

  @impl true
  def handle_params(params, _, socket),
    do: {:noreply, socket |> assign(page: Page.params(params)) |> load()}

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"],
    do:
      {:noreply,
       push_patch(socket,
         to: Page.change("/domains", socket.assigns.page, event, params),
         replace: true
       )}

  def handle_event("open_create", _, socket) do
    {:noreply, assign(socket, show_create?: true, form: new_domain_form())}
  end

  def handle_event("close_create", _, socket) do
    {:noreply, assign(socket, show_create?: false, form: new_domain_form())}
  end

  def handle_event(
        "change_create",
        %{"domain" => attrs},
        %{assigns: %{show_create?: true}} = socket
      ) do
    form = attrs |> registration_attrs() |> Domains.change_domain() |> to_form(action: :validate)
    {:noreply, assign(socket, form: form)}
  end

  def handle_event("create", %{"domain" => attrs}, %{assigns: %{show_create?: true}} = socket) do
    case Domains.create_domain(registration_attrs(attrs)) do
      {:ok, domain} ->
        {:noreply,
         socket
         |> put_flash(:info, "Домен добавлен")
         |> push_navigate(to: ~p"/domains/#{domain.id}")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset))}
    end
  end

  def handle_event(event, _, socket) when event in ["change_create", "create"],
    do: {:noreply, socket}

  defp new_domain_form do
    to_form(%{"hostname" => "", "zone" => "", "dns_mode" => "external"}, as: :domain)
  end

  defp registration_attrs(attrs) do
    attrs
    |> Map.take(~w(hostname zone dns_mode _unused_hostname _unused_zone _unused_dns_mode))
    |> Map.put("owner", "client")
    |> Map.put(
      "dns_mode",
      if(attrs["dns_mode"] in [nil, ""], do: "external", else: attrs["dns_mode"])
    )
    |> Map.put("zone", zone_for(attrs))
  end

  defp zone_for(%{"dns_mode" => "regru", "zone" => zone}), do: zone
  defp zone_for(_attrs), do: nil

  defp load(socket) do
    assign(socket,
      result: Page.select(Domains.list_domains(), socket.assigns.page, &{&1.hostname, &1.id})
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path="/domains"
    >
      <div class="bs-infra-toolbar">
        <p class="bs-infra-muted text-sm">Всего: {@result.total}</p>
        <.button
          id="open-domain-create"
          type="button"
          variant="primary"
          phx-click="open_create"
        >
          <.icon name="plus" class="size-4" /> Добавить домен
        </.button>
      </div>
      <.infrastructure_dialog
        :if={@show_create?}
        id="domain-create-dialog"
        title="Добавить домен"
        description="Добавьте адрес в реестр Bastion, чтобы позже привязать его к франшизе."
        return_focus="open-domain-create"
        close_event="close_create"
      >
        <.form
          for={@form}
          id="new-domain"
          phx-change="change_create"
          phx-submit="create"
          class="bs-infra-form"
        >
          <div>
            <.input
              field={@form[:hostname]}
              label="Адрес домена"
              placeholder="pizza.example.com"
              hint="Введите адрес без https://, порта и пути."
              phx-debounce="300"
              required
            />
          </div>
          <div>
            <.input
              field={@form[:dns_mode]}
              type="select"
              options={[
                {"У другого DNS-провайдера", "external"},
                {"Через подключённый REG.RU", "regru"}
              ]}
              label="Где настраиваются DNS-записи?"
            />
            <p class="mt-1 text-xs bs-infra-muted">{dns_mode_help(@form[:dns_mode].value)}</p>
          </div>
          <div :if={@form[:dns_mode].value == "regru"}>
            <.input
              field={@form[:zone]}
              label="DNS-зона в REG.RU"
              placeholder="example.com"
              phx-debounce="300"
              required
            />
            <p class="mt-1 text-xs bs-infra-muted">
              Зона — домен, внутри которого провайдер хранит записи этого адреса.
            </p>
          </div>
          <div id="domain-create-summary" class="bs-infra-callout">
            <p>Адрес: <strong>{normalized_address(@form[:hostname].value)}</strong></p>
            <p>DNS: {domain_dns_label(@form[:dns_mode].value)}</p>
            <p :if={@form[:dns_mode].value == "regru"}>
              Зона: {normalized_address(@form[:zone].value)}
            </p>
          </div>
          <div class="bs-infra-actions">
            <.button type="button" variant="outline" phx-click="close_create">Отмена</.button>
            <.button
              type="submit"
              variant="primary"
              phx-disable-with="Добавляем…"
            >Добавить домен</.button>
          </div>
        </.form>
      </.infrastructure_dialog>
      <div id="domains" class="bs-infra-card">
        <.data_table
          id="domain-list"
          base="/domains"
          result={@result}
          empty="Адресов пока нет."
        >
          <:heading>
            <th scope="col">Адрес</th><th scope="col">DNS</th><th scope="col">Состояние</th><th scope="col">
              Франшиза
            </th>
          </:heading>
          <:row :let={items}>
            <tr :for={domain <- items} id={"domain-#{domain.id}"}>
              <td>
                <.link navigate={~p"/domains/#{domain.id}"} class="bs-link font-medium">{domain.hostname}</.link>
              </td>
              <td data-label="DNS">
                {domain_dns_label(domain.dns_mode)}
                <p :if={domain.zone} class="bs-infra-muted text-xs">{domain.zone}</p>
              </td>
              <td data-label="Состояние"><.domain_badge state={domain.state} /></td>
              <td :if={active_binding(domain)} data-label="Франшиза">
                <.link
                  navigate={~p"/instances/#{active_binding(domain).instance_id}"}
                  class="bs-link font-medium"
                >
                  {active_binding(domain).instance.name}
                </.link>
              </td>
              <td :if={!active_binding(domain)} data-label="Франшиза" class="bs-infra-muted">
                —
              </td>
            </tr>
          </:row>
        </.data_table>
      </div>
    </Layouts.app>
    """
  end

  defp dns_mode_help("regru"), do: "Bastion управляет записями в доступной зоне REG.RU."

  defp dns_mode_help(_),
    do: "При привязке добавьте записи у своего DNS-провайдера и подтвердите адрес записью TXT."

  defp normalized_address(value) when is_binary(value) do
    case Domain.normalize(value) do
      "" -> "—"
      address -> address
    end
  end

  defp normalized_address(_), do: "—"

  defp active_binding(domain), do: Enum.find(domain.bindings, &(&1.state != "released"))
end
