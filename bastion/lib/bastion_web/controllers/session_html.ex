defmodule BastionWeb.SessionHTML do
  @moduledoc "The sign-in shell of Bastion, built like the Delivest admin login."

  use BastionWeb, :html

  attr :form, :any, required: true
  attr :flash, :map, default: %{}

  def new(assigns) do
    ~H"""
    <.auth_shell flash={@flash}>
      <div class="text-center">
        <h1 class="font-display text-2xl font-bold">Бастион</h1>
        <p class="text-sm text-base-content/60">Войдите, чтобы продолжить</p>
      </div>
      <.form for={@form} id="login-form" action={~p"/login"} class="flex flex-col gap-2">
        <.input
          field={@form[:login]}
          type="text"
          label="Логин"
          placeholder="Введите логин"
          autocomplete="username"
          required
        />
        <.input
          field={@form[:password]}
          type="password"
          label="Пароль"
          placeholder="••••••••"
          autocomplete="current-password"
          required
        />
        <button
          id="login-submit"
          type="submit"
          class="btn btn-primary mt-4 w-full phx-submit-loading:opacity-70"
          phx-disable-with="Входим…"
        >
          Войти <.icon name="hero-chevron-right" />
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
    assigns = Map.put(assigns, :ttl, Bastion.LoginCodes.ttl_minutes())

    ~H"""
    <.auth_shell flash={@flash}>
      <div class="text-center">
        <h1 class="font-display text-2xl font-bold">Код из Telegram</h1>
        <p class="text-sm text-base-content/60">
          Бот прислал 6 цифр. Код действует {@ttl} минут.
        </p>
      </div>
      <.form for={@form} id="login-code-form" action={~p"/login/code"} class="flex flex-col gap-2">
        <.input
          field={@form[:code]}
          label="Код"
          inputmode="numeric"
          autocomplete="one-time-code"
          pattern="[0-9]*"
          maxlength="6"
          autofocus
          required
          class="input w-full text-center text-2xl tracking-[0.5em] font-mono"
        />
        <button
          id="login-code-submit"
          type="submit"
          class="btn btn-primary mt-4 w-full phx-submit-loading:opacity-70"
          phx-disable-with="Проверяем…"
        >
          Войти <.icon name="hero-chevron-right" />
        </button>
      </.form>
      <.link id="login-code-restart" href={~p"/login"} class="btn btn-ghost w-full">
        Вернуться ко входу
      </.link>
    </.auth_shell>
    """
  end

  attr :flash, :map, required: true
  slot :inner_block, required: true

  defp auth_shell(assigns) do
    ~H"""
    <div class="foundation-shell min-h-screen bg-base-200 text-base-content">
      <div class="absolute right-4 top-4 z-10 flex items-center gap-2">
        <BastionWeb.Shell.theme_toggle />
      </div>
      <div class="flex min-h-screen flex-col items-center justify-center px-4 pb-4 pt-20">
        <div class="w-full max-w-md space-y-4 rounded-box border border-base-300 bg-base-100 p-6">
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
    <div :if={@message} role="alert" class="alert alert-error">
      <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
      <span>{@message}</span>
    </div>
    """
  end

  def error_flash(assigns), do: ~H""
end
