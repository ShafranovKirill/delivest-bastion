defmodule BastionWeb.DomainLive.Index do
  use BastionWeb, :live_view
  alias Bastion.Domains
  alias Bastion.Domains.Domain
  import BastionWeb.Shared.Status, only: [domain_dns_label: 1, domain_state_label: 1]

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Домены",
       show_create?: false,
       form: new_domain_form()
     )
     |> load()}
  end

  @impl true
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
    domains = Domains.list_domains()

    socket
    |> assign(:domain_count, length(domains))
    |> stream(:domains, domains, reset: true, dom_id: &"domain-#{&1.id}")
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
      <div class="flex justify-end">
        <button id="open-domain-create" type="button" class="btn btn-primary" phx-click="open_create">
          Добавить домен
        </button>
      </div>
      <div
        :if={@show_create?}
        id="domain-create-dialog"
        phx-hook="NodeWizard"
        role="dialog"
        aria-modal="true"
        aria-labelledby="domain-create-title"
        class="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4"
        phx-window-keydown="close_create"
        phx-key="Escape"
      >
        <section class="max-h-[90vh] w-full max-w-lg overflow-y-auto rounded-xl bg-base-100 p-6 shadow-xl">
          <h2 id="domain-create-title" class="text-xl font-semibold">Добавить домен</h2>
          <p class="mt-2 text-sm text-base-content/70">
            Добавьте адрес в реестр Bastion, чтобы позже привязать его к франшизе.
          </p>
          <.form
            for={@form}
            id="new-domain"
            phx-change="change_create"
            phx-submit="create"
            class="mt-5 space-y-5"
          >
            <div>
              <.input
                field={@form[:hostname]}
                label="Адрес домена"
                placeholder="pizza.example.com"
                phx-debounce="300"
                required
              />
              <p class="mt-1 text-xs text-base-content/60">
                Введите адрес без https://, порта и пути.
              </p>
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
              <p class="mt-1 text-xs text-base-content/60">{dns_mode_help(@form[:dns_mode].value)}</p>
            </div>
            <div :if={@form[:dns_mode].value == "regru"}>
              <.input
                field={@form[:zone]}
                label="DNS-зона в REG.RU"
                placeholder="example.com"
                phx-debounce="300"
                required
              />
              <p class="mt-1 text-xs text-base-content/60">
                Зона — домен, внутри которого провайдер хранит записи этого адреса.
              </p>
            </div>
            <div id="domain-create-summary" class="rounded-lg bg-base-200 p-3 text-sm">
              <p>Адрес: <strong>{normalized_address(@form[:hostname].value)}</strong></p>
              <p>DNS: {domain_dns_label(@form[:dns_mode].value)}</p>
              <p :if={@form[:dns_mode].value == "regru"}>
                Зона: {normalized_address(@form[:zone].value)}
              </p>
            </div>
            <div class="flex justify-end gap-2">
              <button type="button" class="btn btn-ghost" phx-click="close_create">Отмена</button>
              <button type="submit" class="btn btn-primary">Добавить домен</button>
            </div>
          </.form>
        </section>
      </div>
      <div id="domains" class="overflow-x-auto rounded-xl border border-base-300">
        <table class="table">
          <thead>
            <tr>
              <th>Адрес</th><th>Зона</th><th>DNS</th><th>Состояние</th><th>Франшиза</th>
            </tr>
          </thead>
          <tbody id="domain-rows" phx-update="stream">
            <tr :for={{dom_id, domain} <- @streams.domains} id={dom_id}>
              <td>
                <.link navigate={~p"/domains/#{domain.id}"} class="link">{domain.hostname}</.link>
              </td>
              <td>{domain.zone || "—"}</td><td>{domain_dns_label(domain.dns_mode)}</td><td>
                {domain_state_label(domain.state)}
              </td>
              <td :if={active_binding(domain)}>
                <.link navigate={~p"/instances/#{active_binding(domain).instance_id}"} class="link">
                  {active_binding(domain).instance.name}
                </.link>
              </td>
              <td :if={!active_binding(domain)}>Свободен</td>
            </tr>
          </tbody>
        </table>
        <p :if={@domain_count == 0} class="p-4">Адресов пока нет.</p>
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
