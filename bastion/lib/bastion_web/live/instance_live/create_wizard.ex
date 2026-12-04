defmodule BastionWeb.InstanceLive.CreateWizard do
  use BastionWeb, :html

  alias Bastion.{Fleet, ManagedInstances}
  import BastionWeb.Shared.InfrastructureComponents
  import BastionWeb.Shared.Status, only: [domain_dns_label: 1]

  attr :step, :integer, required: true
  attr :draft, :map, required: true
  attr :draft_token, :string, required: true
  attr :preview, :map, default: nil
  attr :nodes, :list, required: true
  attr :error, :string, default: nil
  attr :confirm_cancel, :boolean, required: true

  def create_wizard(assigns) do
    assigns = assign(assigns, :form, to_form(assigns.draft, as: :franchise))

    ~H"""
    <.infrastructure_dialog
      id="managed-create-dialog"
      title={question(@step)}
      description={"Шаг #{@step} из 5"}
      step={@step}
      return_focus="managed-create-open"
      close_event="create_cancel"
      request_close
    >
      <.form
        for={@form}
        id="managed-create-form"
        phx-hook="FranchiseDraft"
        data-draft-id={@draft["instance_id"]}
        phx-change="create_change"
        phx-auto-recover="create_recover"
        phx-submit={if @step == 5, do: "create_managed", else: "create_next"}
        class="bs-infra-form"
      >
        <input type="hidden" name="draft_token" value={@draft_token} />
        <div :if={@step == 1}>
          <.input
            field={@form[:name]}
            label="Название франшизы"
            placeholder="Пицца Маркет"
            required
          />
          <p class="text-sm bs-infra-muted">
            Так франшиза будет называться в списках и журнале Bastion.
          </p>
        </div>

        <div :if={@step == 2} class="space-y-2">
          <.input
            field={@form[:short_name]}
            label="Короткое имя"
            placeholder="pizza-market"
            required
          />
          <p class="text-sm bs-infra-muted">
            {ManagedInstances.short_name_rules()} Например, pizza-market. Bastion использует
            короткое имя в технических именах и поддомене Delivest.
          </p>
          <p :if={@preview} id="managed-create-subdomain" class="text-sm">
            Поддомен Delivest <strong>{@preview.site_hostname}</strong>
          </p>
        </div>

        <div :if={@step == 3} class="space-y-4">
          <.input
            field={@form[:site_choice]}
            type="select"
            label="Адрес сайта"
            options={[{"Поддомен Delivest", "subdomain"}, {"Свой домен", "custom"}]}
          />
          <p :if={@draft["site_choice"] == "subdomain"} class="text-sm bs-infra-muted">
            Bastion настроит записи в зоне Delivest через REG.RU.
          </p>
          <div :if={@draft["site_choice"] == "custom"} class="space-y-3">
            <.input
              field={@form[:site_hostname]}
              label="Полный адрес сайта"
              placeholder="pizza.example.com"
              required
            />
            <.input
              field={@form[:dns_mode]}
              type="select"
              label="Где настраиваются DNS-записи?"
              options={[
                {"У другого DNS-провайдера", "external"},
                {"Через подключённый REG.RU", "regru"}
              ]}
            />
            <p :if={@draft["dns_mode"] == "external"} class="text-sm bs-infra-muted">
              После отправки Bastion покажет TXT-запись. Добавьте её у своего DNS-провайдера, чтобы подтвердить адрес.
            </p>
            <.input
              :if={@draft["dns_mode"] == "regru"}
              field={@form[:zone]}
              label="DNS-зона в REG.RU"
              placeholder="example.com"
              required
            />
            <p :if={@draft["dns_mode"] == "regru"} class="text-sm bs-infra-muted">
              Зона должна содержать адрес сайта. Для pizza.example.com это, например, example.com.
            </p>
          </div>
          <.addresses :if={@preview} preview={@preview} />
        </div>

        <div :if={@step == 4} class="space-y-3">
          <.input
            :if={@nodes != []}
            field={@form[:node_id]}
            type="select"
            label="Сервер"
            options={Enum.map(@nodes, &{&1.name, &1.id})}
            prompt="Выберите сервер"
            required
          />
          <p :if={@nodes == []} id="managed-create-no-server" class="bs-alert">
            Нет сервера, готового к размещению.
            <.link navigate={~p"/nodes"} class="bs-link">Серверы</.link>
          </p>
          <p :if={@nodes != []} class="text-sm bs-infra-muted">
            Выберите сервер, на котором будут работать витрина, API и медиа франшизы.
          </p>
          <.node_resources :for={node <- @nodes} node={node} />
        </div>

        <div :if={@step == 5} class="space-y-3 text-sm">
          <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1">
            <dt>Название</dt><dd class="break-all">{@draft["name"]}</dd>
            <dt>Короткое имя</dt><dd>{@draft["short_name"]}</dd>
            <dt>Сервер</dt><dd>{server_name(@nodes, @draft["node_id"])}</dd>
            <dt :if={@preview}>DNS витрины</dt>
            <dd :if={@preview}>{domain_dns_label(@preview.dns_mode)}</dd>
          </dl>
          <.addresses :if={@preview} preview={@preview} />
          <p class="bs-infra-muted">
            Bastion создаст отдельное размещение и начнёт настройку маршрутов. Ход работы будет виден в карточке франшизы.
          </p>
        </div>

        <p :if={@error} id="managed-create-error" role="alert" class="bs-alert bs-danger">
          {@error}
        </p>
        <div class="bs-infra-actions bs-infra-divider">
          <button
            type="button"
            id="managed-create-cancel"
            class="bs-button bs-button-outline mr-auto"
            phx-click="create_cancel"
          >Отмена</button>
          <button
            :if={@step > 1}
            type="button"
            class="bs-button bs-button-outline"
            phx-click="create_back"
          >Назад</button>
          <button
            id="managed-create-submit"
            type="submit"
            class="bs-button bs-button-primary"
            disabled={@step == 4 and @nodes == []}
            phx-disable-with={if @step == 5, do: "Создаём…", else: "Проверяем…"}
          >{if @step == 5, do: "Создать франшизу", else: "Далее"}</button>
        </div>
      </.form>
    </.infrastructure_dialog>

    <.infrastructure_dialog
      :if={@confirm_cancel}
      id="managed-create-cancel-confirm"
      title="Отменить создание франшизы?"
      description="Введённые данные будут потеряны."
      return_focus="managed-create-cancel"
      close_event="create_keep"
      variant="alert"
      request_close
    >
      <div class="bs-infra-actions mt-4">
        <button type="button" class="bs-button bs-button-outline" phx-click="create_keep" autofocus>
          Продолжить
        </button>
        <button type="button" class="bs-button bs-button-danger" phx-click="create_discard">
          Удалить черновик
        </button>
      </div>
    </.infrastructure_dialog>
    """
  end

  defp question(1), do: "Как называется франшиза?"
  defp question(2), do: "Какое короткое имя использовать?"
  defp question(3), do: "На каком адресе открыть сайт?"
  defp question(4), do: "На каком сервере разместить франшизу?"
  defp question(5), do: "Всё верно?"

  defp server_name(nodes, id) do
    case Enum.find(nodes, &(&1.id == id)) do
      nil -> "Сервер больше не готов"
      node -> node.name
    end
  end

  attr :preview, :map, required: true

  defp addresses(assigns) do
    ~H"""
    <dl
      id="managed-create-addresses"
      class="bs-infra-callout grid grid-cols-[auto_minmax(0,1fr)] gap-x-3 gap-y-1"
    >
      <dt>Витрина</dt><dd class="break-all">{@preview.site_hostname}</dd>
      <dt>API</dt><dd class="break-all">{@preview.api_hostname}</dd>
      <dt>Медиа</dt><dd class="break-all">{@preview.media_hostname}</dd>
    </dl>
    <p :if={@preview.dns_mode == "external"} class="text-sm bs-infra-muted">
      Записи API и медиа Bastion настроит в зоне Delivest через REG.RU.
    </p>
    """
  end

  attr :node, :map, required: true

  defp node_resources(assigns) do
    assigns = assign(assigns, :resources, Fleet.node_resources(assigns.node))

    ~H"""
    <div
      id={"managed-create-node-#{@node.id}"}
      class="bs-infra-card bs-infra-section space-y-1 text-sm"
    >
      <strong>{@node.name}</strong>
      <p class="bs-infra-muted">
        {if @resources.fresh, do: "Свежие показатели", else: "Последние показатели"} · {Fleet.time(
          @node.sampled_at
        )}
      </p>
      <dl class="flex flex-wrap gap-x-4 gap-y-1">
        <div>
          <dt class="inline">Свободная RAM</dt>

          <dd class="inline">{Fleet.capacity(@resources.ram)}</dd>
        </div>
        <div>
          <dt class="inline">Свободное место</dt>

          <dd class="inline">{Fleet.capacity(@resources.disk)}</dd>
        </div>
      </dl>
      <p :for={warning <- @resources.warnings} class="text-warning">{warning}</p>
    </div>
    """
  end
end
