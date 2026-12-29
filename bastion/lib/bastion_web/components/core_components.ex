defmodule BastionWeb.CoreComponents do
  @moduledoc """
  Provides core UI components.

  At first glance, this module may seem daunting, but its goal is to provide
  core building blocks for your application, such as tables, forms, and
  inputs. The components consist mostly of markup and are well-documented
  with doc strings and declarative assigns. You may customize and style
  them in any way you want, based on your application growth and needs.

  The interface uses Tailwind CSS and the shared Bastion styles.

    * [Tailwind CSS](https://tailwindcss.com) - the foundational framework
      we build on. You will use it for layout, sizing, flexbox, grid, and
      spacing.

    * [Lucide](https://lucide.dev/) - see `icon/1` for usage.

    * [Phoenix.Component](https://phoenix-live-view.hexdocs.pm/Phoenix.Component.html) -
      the component system used by Phoenix. Some components, such as `<.link>`
      and `<.form>`, are defined there.

  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc """
  Renders flash notices.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash
        id="welcome-back"
        kind={:info}
        phx-mounted={show("#welcome-back") |> JS.remove_attribute("hidden")}
        hidden
      >
        Welcome Back!
      </.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      role={if @kind == :error, do: "alert", else: "status"}
      class="bs-toast"
      data-slot="toast"
      data-bastion-flash={@id in ["flash-info", "flash-error"]}
      {@rest}
    >
      <div class={[
        "bs-alert",
        @kind == :error && "bs-danger"
      ]}>
        <.icon :if={@kind == :info} name="info" class="size-5 shrink-0" />
        <.icon :if={@kind == :error} name="circle-alert" class="size-5 shrink-0" />
        <div>
          <p :if={@title} class="font-semibold">{@title}</p>
          <p data-flash-message>{msg}</p>
        </div>
        <div class="flex-1" />
        <button
          :if={@id not in ["client-error", "server-error"]}
          type="button"
          class="bs-icon-button self-start"
          aria-label="Закрыть уведомление"
          phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
        >
          <.icon name="x" class="size-5 opacity-40 group-hover:opacity-70" />
        </button>
      </div>
    </div>
    """
  end

  @doc """
  Renders a button with navigation support.

  ## Examples

      <.button type="submit">Send!</.button>
      <.button phx-click="go" variant="primary">Send!</.button>
      <.button navigate={~p"/"}>Home</.button>
  """
  attr :rest, :global,
    include: ~w(href navigate patch method download name value autofocus form target rel)

  attr :class, :any, default: nil
  attr :type, :string, values: ~w(button submit reset), default: "button"
  attr :disabled, :boolean, default: false
  attr :busy, :boolean, default: false
  attr :variant, :string, values: ~w(primary outline danger icon), default: "outline"
  slot :inner_block, required: true

  def button(assigns) do
    style =
      if assigns.variant == "icon",
        do: "bs-icon-button bs-button-outline",
        else: "bs-button bs-button-#{assigns.variant}"

    link = Enum.any?([:href, :navigate, :patch], &assigns.rest[&1])

    assigns =
      assign(assigns,
        styles: [style, assigns.class],
        link: link,
        locked: assigns.busy || assigns.disabled
      )

    ~H"""
    <.link :if={@link && !@locked} class={@styles} {@rest}>{render_slot(@inner_block)}</.link>
    <button
      :if={!@link || @locked}
      class={@styles}
      type={@type}
      disabled={@locked}
      aria-busy={@busy && "true"}
      {Map.drop(@rest, [:href,:navigate,:patch,:method,:download,:target,:rel])}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument,
  which is used to retrieve the input name, id, and values.
  Otherwise all attributes may be passed explicitly.

  ## Types

  This function accepts all HTML input types, considering that:

    * You may also set `type="select"` to render a `<select>` tag

    * `type="checkbox"` is used exclusively to render boolean values

    * For live file uploads, see `Phoenix.Component.live_file_input/1`

  See https://developer.mozilla.org/en-US/docs/Web/HTML/Element/input
  for more information. Unsupported types, such as radio, are best
  written directly in your templates.

  ## Examples

  ```heex
  <.input field={@form[:email]} type="email" />
  <.input name="my-input" errors={["oh no!"]} />
  ```

  ## Select type

  When using `type="select"`, you must pass the `options` and optionally
  a `value` to mark which option should be preselected.

  ```heex
  <.input field={@form[:user_type]} type="select" options={["Admin": "admin", "User": "user"]} />
  ```

  For more information on what kind of data can be passed to `options` see
  [`options_for_select`](https://phoenix-html.hexdocs.pm/Phoenix.HTML.Form.html#options_for_select/2).
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :hint, :string, default: nil
  attr :unit, :string, default: nil
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :error_class, :any, default: nil, doc: "the input error class to use over defaults"

  attr :rest, :global,
    include:
      ~w(accept autocomplete capture cols disabled form inputmode list max maxlength min minlength
                multiple pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="bs-field">
      <label for={@id}>
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <span class="bs-checkbox-label">
          <input
            type="checkbox"
            aria-invalid={@errors != [] && "true"}
            aria-describedby={description_ids(@id, @errors, @hint)}
            id={@id}
            name={@name}
            value="true"
            checked={@checked}
            class={@class || "bs-checkbox"}
            {@rest}
          />{@label}
        </span>
        <span :if={@unit} class="bs-infra-muted text-sm">{@unit}</span>
      </label>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="bs-infra-muted text-sm">{@hint}</p>
      <.error :for={{msg, index} <- Enum.with_index(@errors)} id={@id && "#{@id}-error-#{index}"}>
        {msg}
      </.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="bs-field">
      <label for={@id}>
        <span :if={@label} class="bs-field-label">{@label}</span>
        <select
          aria-invalid={@errors != [] && "true"}
          aria-describedby={description_ids(@id, @errors, @hint)}
          id={@id}
          name={@name}
          class={[@class || "bs-input bs-select", @errors != [] && (@error_class || "bs-field-error")]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
        <span :if={@unit} class="bs-infra-muted text-sm">{@unit}</span>
      </label>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="bs-infra-muted text-sm">{@hint}</p>
      <.error :for={{msg, index} <- Enum.with_index(@errors)} id={@id && "#{@id}-error-#{index}"}>
        {msg}
      </.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="bs-field">
      <label for={@id}>
        <span :if={@label} class="bs-field-label">{@label}</span>
        <textarea
          aria-invalid={@errors != [] && "true"}
          aria-describedby={description_ids(@id, @errors, @hint)}
          id={@id}
          name={@name}
          class={[
            @class || "bs-input bs-textarea",
            @errors != [] && (@error_class || "bs-field-error")
          ]}
          {@rest}
        >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
        <span :if={@unit} class="bs-infra-muted text-sm">{@unit}</span>
      </label>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="bs-infra-muted text-sm">{@hint}</p>
      <.error :for={{msg, index} <- Enum.with_index(@errors)} id={@id && "#{@id}-error-#{index}"}>
        {msg}
      </.error>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="bs-field">
      <label for={@id}>
        <span :if={@label} class="bs-field-label">{@label}</span>
        <input
          aria-invalid={@errors != [] && "true"}
          aria-describedby={description_ids(@id, @errors, @hint)}
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[
            @class || "bs-input",
            @errors != [] && (@error_class || "bs-field-error")
          ]}
          {@rest}
        />
        <span :if={@unit} class="bs-infra-muted text-sm">{@unit}</span>
      </label>
      <p :if={@hint} id={@id && "#{@id}-hint"} class="bs-infra-muted text-sm">{@hint}</p>
      <.error :for={{msg, index} <- Enum.with_index(@errors)} id={@id && "#{@id}-error-#{index}"}>
        {msg}
      </.error>
    </div>
    """
  end

  defp description_ids(nil, _, _), do: nil
  defp description_ids(_, [], nil), do: nil

  defp description_ids(id, errors, hint) do
    ids = Enum.map(Enum.with_index(errors), fn {_, index} -> "#{id}-error-#{index}" end)
    Enum.join(if(hint, do: ["#{id}-hint" | ids], else: ids), " ")
  end

  # Helper used by inputs to generate form errors
  defp error(assigns) do
    ~H"""
    <p id={@id} class="mt-1.5 flex gap-2 items-center text-sm bs-danger">
      <.icon name="circle-alert" class="size-5" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  Renders a header with title.
  """
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={[@actions != [] && "flex items-center justify-between gap-6", "pb-4"]}>
      <div>
        <h1 class="text-lg font-semibold leading-8">
          {render_slot(@inner_block)}
        </h1>
        <p :if={@subtitle != []} class="text-sm text-base-content/70">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  @icon_source Path.expand("../../../priv/lucide/icons.json", __DIR__)
  @external_resource @icon_source
  %{"icons" => icons} = @icon_source |> File.read!() |> Jason.decode!()
  @icons icons

  @doc "Renders a Lucide icon."
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(assigns) do
    assigns = assign(assigns, :drawing, Map.fetch!(@icons, assigns.name))

    ~H"""
    <svg
      class={@class}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="2"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      {Phoenix.HTML.raw(@drawing)}
    </svg>
    """
  end

  ## JS Commands

  def show(js \\ %JS{}, selector) do
    JS.show(js,
      to: selector,
      time: 300,
      transition:
        {"transition-all ease-out duration-300",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95",
         "opacity-100 translate-y-0 sm:scale-100"}
    )
  end

  def hide(js \\ %JS{}, selector) do
    JS.hide(js,
      to: selector,
      time: 200,
      transition:
        {"transition-all ease-in duration-200", "opacity-100 translate-y-0 sm:scale-100",
         "opacity-0 translate-y-4 sm:translate-y-0 sm:scale-95"}
    )
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # You can make use of gettext to translate error messages by
    # uncommenting and adjusting the following code:

    # if count = opts[:count] do
    #   Gettext.dngettext(BastionWeb.Gettext, "errors", msg, msg, count, opts)
    # else
    #   Gettext.dgettext(BastionWeb.Gettext, "errors", msg, opts)
    # end

    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end

  @doc """
  Translates the errors for a field from a keyword list of errors.
  """
  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  attr :title, :string, required: true
  attr :for, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  def setting_row(assigns) do
    ~H"""
    <div class="bs-setting-row">
      <div>
        <label class="font-medium" for={@for}>{@title}</label>
        <p :if={@hint} class="bs-infra-muted text-sm">{@hint}</p>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true

  slot :panel, required: true do
    attr :title, :string, required: true
  end

  def section_tabs(assigns) do
    ~H"""
    <div id={@id} class={length(@panel) > 1 && "bs-section-tabs"}>
      <div :if={length(@panel) > 1} role="group" aria-label="Разделы формы">
        <.button
          :for={{panel, index} <- Enum.with_index(@panel)}
          data-panel={index}
          aria-controls={"#{@id}-#{index}"}
          aria-pressed={to_string(index == 0)}
        >{panel.title}</.button>
      </div>
      <div
        :for={{panel, index} <- Enum.with_index(@panel)}
        id={"#{@id}-#{index}"}
        data-form-panel={index}
        hidden={index != 0}
        class="space-y-3 min-w-0"
      >
        {render_slot(panel)}
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :base, :string, required: true
  attr :result, :map, required: true
  attr :empty, :string, required: true
  attr :private_search, :string, default: nil
  attr :pagination_base, :string, default: nil
  attr :chronological, :boolean, default: false
  attr :loading, :boolean, default: false
  attr :error, :string, default: nil
  slot :heading, required: true
  slot :row, required: true
  slot :filters
  slot :actions

  def data_table(assigns) do
    ~H"""
    <.form
      for={%{}}
      id={"#{@id}-filters"}
      action={if @private_search, do: @base}
      class="bs-table-tools"
      phx-change="filter"
      phx-submit="filter"
    >
      <.input
        type="search"
        id={"#{@id}-q"}
        name={if @private_search, do: "contact_search", else: "q"}
        value={@private_search || @result.q}
        aria-label={if @private_search, do: "Имя или контакт", else: "Поиск по названию"}
        placeholder={if @private_search, do: "Имя или контакт", else: "Поиск по названию"}
        phx-debounce="250"
      />
      {render_slot(@filters)}
      <.input
        type="select"
        name="sort"
        value={@result.sort}
        aria-label="Сортировка"
        options={
          if @chronological,
            do: [{"Сначала новые", "asc"}, {"Сначала старые", "desc"}],
            else: [{"По названию А–Я", "asc"}, {"По названию Я–А", "desc"}]
        }
      />
      <.button patch={@base}>Сбросить</.button>
      {render_slot(@actions)}
    </.form>
    <div :if={@loading} role="status" aria-label="Загрузка" class="bs-skeleton"></div>
    <p :if={@error} role="alert" class="bs-alert bs-danger">{@error}</p>
    <table :if={!@loading && !@error} id={@id} class="bs-infra-table" data-slot="table">
      <thead>
        <tr>{render_slot(@heading)}</tr>
      </thead>
      <tbody>{render_slot(@row, @result.items)}</tbody>
    </table>
    <p :if={!@loading && !@error && @result.total == 0} class="bs-infra-empty" role="status">
      {if @result.q == "", do: @empty, else: "Ничего не найдено"}
    </p>
    <.pagination
      :if={!@loading && !@error}
      id={@id}
      base={@pagination_base || @base}
      result={@result}
    />
    """
  end

  def pagination(assigns) do
    ~H"""
    <div :if={@result.total > 20} class="bs-table-tools" data-pagination>
      <span>Всего {@result.total}</span>
      <.form for={%{}} phx-change="resize" id={"#{@id}-size"}>
        <.input
          type="select"
          aria-label="Строк на странице"
          name="size"
          value={@result.size}
          options={[20, 50, 100]}
        />
      </.form>
      <div :if={@result.pages > 1} class="flex items-center gap-2">
        <.button
          variant="icon"
          aria-label="Предыдущая страница"
          disabled={@result.page == 1}
          patch={BastionWeb.Shared.Page.path(@base, @result, @result.page - 1)}
        >←</.button>
        {@result.page} / {@result.pages}
        <.button
          variant="icon"
          aria-label="Следующая страница"
          disabled={@result.page == @result.pages}
          patch={BastionWeb.Shared.Page.path(@base, @result, @result.page + 1)}
        >→</.button>
      </div>
    </div>
    """
  end
end
