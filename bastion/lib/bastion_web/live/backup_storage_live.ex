defmodule BastionWeb.BackupStorageLive do
  use BastionWeb, :live_view
  import BastionWeb.Shared.InfrastructureComponents, only: [section: 1]

  alias Bastion.{BackupStorage, Storage}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Настройки S3", checking: false, revision: 0) |> load()}
  end

  @impl true
  def handle_event("validate", %{"backup_storage" => attrs}, socket) do
    form = socket.assigns.profile |> BackupStorage.change(attrs) |> to_form(action: :validate)
    {:noreply, assign(socket, form: form)}
  end

  def handle_event("save", %{"revision" => revision, "backup_storage" => attrs}, socket) do
    if !socket.assigns.checking && revision == Integer.to_string(socket.assigns.revision) do
      save(socket, attrs)
    else
      {:noreply, socket}
    end
  end

  def handle_event("save", _, socket), do: {:noreply, socket}

  def handle_event("check", _, %{assigns: %{checking: false, profile: %{id: id}}} = socket)
      when not is_nil(id) do
    profile = socket.assigns.profile

    {:noreply,
     socket
     |> assign(:checking, true)
     |> start_async(:check_storage, fn ->
       with {:ok, target} <- BackupStorage.target(profile),
            true <- Storage.configured?(target) do
         Storage.check(target)
       end
     end)}
  end

  def handle_event("check", _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:check_storage, {:ok, :ok}, socket) do
    {:noreply,
     socket
     |> assign(:checking, false)
     |> put_flash(:info, "Проверка записи, чтения и удаления прошла")}
  end

  def handle_async(:check_storage, _result, socket) do
    {:noreply,
     socket
     |> assign(:checking, false)
     |> put_flash(:error, "Проверка S3 не прошла. Проверьте адрес, бакет и права доступа.")}
  end

  defp save(socket, attrs) do
    case BackupStorage.save(attrs) do
      {:ok, _profile} ->
        {:noreply,
         socket
         |> update(:revision, &(&1 + 1))
         |> load()
         |> put_flash(:info, "Хранилище бэкапов сохранено")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp load(socket) do
    profile = BackupStorage.current() || %BackupStorage{}
    profile = %{profile | region: profile.region || "us-east-1"}
    assign(socket, profile: profile, form: to_form(BackupStorage.change(profile)))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      current_path={~p"/settings/s3"}
      section_path={~p"/settings/s3"}
      group_title="Настройки"
    >
      <:navigation><BastionWeb.MonitoringLive.tabs path="/settings/s3" /></:navigation>
      <div class="mx-auto max-w-3xl space-y-5">
        <.section id="backup-storage-heading" title="Хранилище бэкапов Node">
          <.form
            for={@form}
            id="backup-storage-form"
            phx-hook="DraftForm"
            data-revision={@revision}
            phx-change="validate"
            phx-submit="save"
          >
            <.input type="hidden" name="revision" value={@revision} />
            <.setting_row title="Хранилище" for={@form[:mode].id}>
              <.input
                field={@form[:mode]}
                type="select"
                options={[{"Локальное S3 на Бастионе", "local"}, {"Внешнее S3", "external"}]}
              />
            </.setting_row>
            <p :if={@form[:mode].value == "local"} class="mb-4 text-sm text-base-content/70">
              Архивы хранятся на сервере Бастиона в SeaweedFS.
            </p>
            <div :if={@form[:mode].value == "external"} class="grid gap-3">
              <.setting_row title="Адрес S3" for={@form[:url].id}>
                <.input
                  field={@form[:url]}
                  type="url"
                  placeholder="https://s3.example.com"
                />
              </.setting_row>
              <.setting_row title="Бакет" for={@form[:bucket].id}>
                <.input field={@form[:bucket]} />
              </.setting_row>
              <.setting_row title="Регион" for={@form[:region].id}>
                <.input field={@form[:region]} />
              </.setting_row>
              <.setting_row title="Access Key ID" for={@form[:access_key].id}>
                <.input field={@form[:access_key]} autocomplete="off" />
              </.setting_row>
              <.setting_row title="Secret Access Key" for={@form[:password].id}>
                <.input
                  field={@form[:password]}
                  type="password"
                  value=""
                  autocomplete="new-password"
                  placeholder={if @profile.encrypted_secret, do: "Сохранён"}
                />
              </.setting_row>
            </div>

            <div class="mt-4 flex flex-wrap gap-2">
              <.button
                id="backup-storage-save"
                phx-disable-with="Сохраняю…"
                variant="primary"
                type="submit"
                disabled={@checking}
              >
                Сохранить
              </.button>
              <.button
                :if={@profile.id}
                id="backup-storage-check"
                variant="outline"
                type="button"
                phx-click="check"
                busy={@checking}
              >
                {if @checking, do: "Проверяем S3…", else: "Проверить сохранённое подключение"}
              </.button>
            </div>
          </.form>
        </.section>
      </div>
    </Layouts.app>
    """
  end
end
