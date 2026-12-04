defmodule BastionWeb.SessionHTML do
  @moduledoc "The sign-in shell of Bastion, built like the Delivest admin login."

  use BastionWeb, :html

  attr :form, :any, required: true
  attr :flash, :map, default: %{}

  def new(assigns) do
    ~H"""
    <.auth_shell flash={@flash}>
      <h1 class="text-2xl font-semibold tracking-tight">Войти</h1>
      <.form for={@form} id="login-form" action={~p"/login"} class="flex flex-col gap-4">
        <.input
          field={@form[:login]}
          type="text"
          label="Логин"
          autocomplete="username"
          required
          class="bs-input"
        />
        <.input
          field={@form[:password]}
          type="password"
          label="Пароль"
          autocomplete="current-password"
          required
          class="bs-input"
        />
        <button
          id="login-submit"
          type="submit"
          class="bs-button bs-button-primary mt-1 w-full"
          phx-disable-with="Входим…"
        >
          Войти
        </button>
      </.form>
      <p :if={Bastion.LoginCodes.required?()} class="text-center text-xs text-base-content/60">
        После пароля бот пришлёт код в Telegram.
      </p>
    </.auth_shell>
    """
  end

  attr :form, :any, required: true
  attr :flash, :map, default: %{}

  def code(assigns) do
    assigns =
      Map.merge(assigns, %{
        ttl: Bastion.LoginCodes.ttl_minutes(),
        code_error: Phoenix.Flash.get(assigns.flash, :error)
      })

    ~H"""
    <.auth_shell flash={@flash}>
      <div class="space-y-1">
        <h1 class="text-2xl font-semibold tracking-tight">Код из Telegram</h1>
        <p class="text-sm text-base-content/60">
          Бот прислал 6 цифр. Код действует {@ttl} минут.
        </p>
      </div>
      <.form for={@form} id="login-code-form" action={~p"/login/code"} class="flex flex-col gap-4">
        <.input
          field={@form[:code]}
          label="Код"
          inputmode="numeric"
          autocomplete="one-time-code"
          pattern="[0-9]*"
          maxlength="6"
          autofocus
          aria-invalid={if @code_error, do: "true"}
          aria-describedby={if @code_error, do: "login-error"}
          required
          class="bs-input bs-code-input"
        />
        <button
          id="login-code-submit"
          type="submit"
          class="bs-button bs-button-primary mt-1 w-full"
          phx-disable-with="Проверяем…"
        >
          Войти
        </button>
      </.form>
      <.link id="login-code-restart" href={~p"/login"} class="bs-button bs-button-outline w-full">
        Вернуться ко входу
      </.link>
    </.auth_shell>
    """
  end

  attr :flash, :map, required: true
  slot :inner_block, required: true

  def auth_shell(assigns) do
    ~H"""
    <div class="foundation-shell bs-auth min-h-dvh text-base-content">
      <div class="absolute right-4 top-4 z-10 flex items-center gap-2">
        <BastionWeb.Shell.theme_toggle />
      </div>
      <div class="flex min-h-dvh flex-col items-center justify-center px-4 pb-4 pt-16">
        <div class="bs-auth-card w-full max-w-sm space-y-4" data-slot="card">
          <div class="mb-5 flex items-center gap-2 text-sm font-semibold">
            <img src={~p"/icons/icon.svg"} class="size-6" alt="" /> Бастион
          </div>
          <.error_flash flash={@flash} />
          {render_slot(@inner_block)}
        </div>
      </div>
    </div>
    """
  end

  # The error the controller put on the page: the one that arrives after the
  # user typed something wrong, not the one moved from a previous request.
  attr :flash, :map, default: nil

  def error_flash(%{flash: flash} = assigns) when is_map(flash) do
    assigns = assign(assigns, :message, Phoenix.Flash.get(flash, :error))

    ~H"""
    <div :if={@message} id="login-error" role="alert" class="bs-alert bs-danger" data-slot="alert">
      <.icon name="triangle-alert" class="size-5 shrink-0" />
      <span>{@message}</span>
    </div>
    """
  end

  def error_flash(assigns), do: ~H""
end
