defmodule BastionWeb.BackupStorageLive do
  use BastionWeb, :live_view

  alias Bastion.{BackupStorage, Storage}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Настройки", checking: false) |> load()}
  end

  @impl true
  def handle_event("validate", %{"backup_storage" => attrs}, socket) do
    form = socket.assigns.profile |> BackupStorage.change(attrs) |> to_form(action: :validate)
    {:noreply, assign(socket, form: form)}
  end

  def handle_event("save", %{"backup_storage" => attrs}, socket) do
    case BackupStorage.save(attrs) do
      {:ok, _profile} ->
        {:noreply, socket |> load() |> put_flash(:info, "Хранилище бэкапов сохранено")}

      {:error, changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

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
    >
      <div class="mx-auto max-w-3xl space-y-5">
        <h1 class="text-2xl font-semibold">Настройки</h1>
        <nav class="tabs tabs-border" aria-label="Настройки Бастиона">
          <.link navigate={~p"/settings/s3"} class="tab tab-active" aria-current="page">S3</.link>
        </nav>

        <section
          aria-labelledby="backup-storage-heading"
          class="space-y-4 rounded-lg border border-base-300 bg-base-100 p-5"
        >
          <h2 id="backup-storage-heading" class="text-lg font-semibold">Хранилище бэкапов Node</h2>

          <.form for={@form} id="backup-storage-form" phx-change="validate" phx-submit="save">
            <.input
              field={@form[:mode]}
              type="select"
              label="Хранилище"
              options={[{"Локальное S3 на Бастионе", "local"}, {"Внешнее S3", "external"}]}
            />
            <p :if={@form[:mode].value == "local"} class="mb-4 text-sm text-base-content/70">
              Архивы хранятся на сервере Бастиона в SeaweedFS.
            </p>
            <div :if={@form[:mode].value == "external"} class="grid gap-x-4 sm:grid-cols-2">
              <.input
                field={@form[:url]}
                type="url"
                label="Адрес S3"
                placeholder="https://s3.example.com"
              />
              <.input field={@form[:bucket]} label="Бакет" />
              <.input field={@form[:region]} label="Регион" />
              <.input field={@form[:access_key]} label="Access Key ID" autocomplete="off" />
              <.input
                field={@form[:password]}
                type="password"
                label="Secret Access Key"
                value=""
                autocomplete="new-password"
                placeholder={if @profile.encrypted_secret, do: "Сохранён"}
              />
            </div>

            <div class="mt-4 flex flex-wrap gap-2">
              <button
                id="backup-storage-save"
                class="btn btn-primary"
                type="submit"
                disabled={@checking}
              >
                Сохранить
              </button>
              <button
                :if={@profile.id}
                id="backup-storage-check"
                class="btn btn-outline"
                type="button"
                phx-click="check"
                disabled={@checking}
              >
                {if @checking, do: "Проверяем S3…", else: "Проверить сохранённое подключение"}
              </button>
            </div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
