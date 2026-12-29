defmodule BastionWeb.LinkLive do
  use BastionWeb, :live_view
  alias Bastion.Landing.{Link, Source}
  alias BastionWeb.Shared.Page
  alias Bastion.{Landing, Repo}
  @base "/landing/links"
  @presets %{
    "telegram" => {"telegram", "partner", ""},
    "vk" => {"vk", "social", ""},
    "direct" => {"yandex", "cpc", ""},
    "site" => {"", "referral", "delivest_sidebar"},
    "custom" => {"", "", ""}
  }

  @impl true
  def handle_params(params, _, socket) do
    page = Page.params(params)
    period = if params["period"] in ~w(today 7 30), do: params["period"]
    base = with_period(@base, period)
    path = if socket.assigns.live_action == :show, do: "#{@base}/#{params["id"]}", else: @base

    socket =
      assign(socket,
        base: @base,
        period: period,
        list: base,
        period_path: fn p -> Page.path(with_period(path, p), page, page.page) end,
        settings: Landing.settings(),
        back: Page.path(base, page, page.page)
      )

    case socket.assigns.live_action do
      :index ->
        result = Page.query(Link.search(page.q, page.sort), page)

        {:noreply,
         assign(socket,
           page_title: "Ссылки",
           result: result,
           stats: Link.stats(Enum.map(result.items, & &1.id), period)
         )}

      :new ->
        old = Link.get(params["version"] || params["copy"])
        draft = Link.draft(old)
        draft = if params["copy"], do: %{draft | previous_id: nil}, else: draft

        attrs =
          Map.merge(draft.tags, %{
            "name" => draft.name,
            "destination" => draft.destination,
            "placement" => draft.placement,
            "comment" => draft.comment,
            "preset" => "custom"
          })

        {:noreply,
         socket
         |> assign(
           page_title: if(draft.previous_id, do: "Новая версия", else: "Создать ссылку"),
           draft: draft
         )
         |> preview(attrs)}

      :show ->
        case Link.get(params["id"]) do
          nil -> {:noreply, push_navigate(socket, to: @base)}
          link -> {:noreply, details(socket, link)}
        end
    end
  end

  defp with_period(path, nil), do: path

  defp with_period(path, p),
    do: path <> if(String.contains?(path, "?"), do: "&", else: "?") <> "period=" <> p

  defp details(socket, link),
    do:
      assign(socket,
        link: link,
        page_title: link.name,
        stats: Link.stats([link.id], socket.assigns.period)[link.id]
      )

  defp preview(socket, attrs) do
    cs = Link.change(socket.assigns.draft, attrs)
    assign(socket, attrs: attrs, preview: if(cs.valid?, do: Ecto.Changeset.apply_changes(cs)))
  end

  @impl true
  def handle_event(event, params, socket) when event in ["filter", "resize"],
    do:
      {:noreply,
       push_patch(socket,
         to: Page.change(socket.assigns.list, socket.assigns.result, event, params)
       )}

  def handle_event("preview", %{"link" => attrs} = params, socket) do
    attrs =
      if params["_target"] == ["link", "preset"] do
        {source, medium, content} = Map.get(@presets, attrs["preset"], {"", "", ""})

        Map.merge(attrs, %{
          "utm_source" => source,
          "utm_medium" => medium,
          "utm_content" => content
        })
      else
        attrs
      end

    {:noreply, preview(socket, attrs)}
  end

  def handle_event("save", %{"link" => attrs}, socket) do
    case Repo.insert(Link.change(socket.assigns.draft, attrs)) do
      {:ok, link} ->
        {:noreply, push_navigate(socket, to: "#{@base}/#{link.id}")}

      {:error, _} ->
        {:noreply,
         put_flash(
           preview(socket, attrs),
           :error,
           "Проверьте название, страницу и обязательные метки. До 300 байт на метку."
         )}
    end
  end

  def handle_event("rename", %{"name" => name}, socket) do
    case Link.rename(socket.assigns.link, name) do
      {:ok, link} -> {:noreply, details(socket, link)}
      _ -> {:noreply, put_flash(socket, :error, "Введите название до 150 символов")}
    end
  end

  def handle_event("archive", %{"id" => id}, %{assigns: %{live_action: :index}} = socket) do
    if item = Enum.find(socket.assigns.result.items, &(to_string(&1.id) == id)),
      do: Link.archive(item)

    {:noreply, push_patch(socket, to: socket.assigns.back)}
  end

  def handle_event("archive", _, socket) do
    {:ok, link} = Link.archive(socket.assigns.link)
    {:noreply, details(socket, link)}
  end

  defp actions(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-2">
      <.button
        phx-click={JS.dispatch("bastion:copy-link")}
        data-url={Link.url(@item, @settings.canonical_url)}
      >Копировать</.button>
      <.button navigate={"#{@base}/new?copy=#{@item.id}"}>Дублировать</.button>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_admin={@current_admin}
      page_title={@page_title}
      group_title="Лендинг"
      current_path="/landing"
    >
      <:back_link :if={@live_action != :index} to={@back} label="Ссылки" />
      <:action :if={@live_action == :index}>
        <.button navigate="/landing/links/new" variant="primary">Создать</.button>
      </:action>
      <:navigation :let={location}>
        <BastionWeb.LandingLive.landing_navigation
          tab="links"
          period={@period || "7"}
          location={location}
        />
      </:navigation>
      <div class="bs-infra-page">
        <BastionWeb.LandingLive.period_links
          :if={@live_action != :new}
          path={@period_path}
          period={@period}
          all
        />
        <p :if={@live_action != :new} class="bs-infra-muted text-sm">Время московское (МСК)</p>
        <p :if={!@settings.tracking_enabled}>Счётчик выключен. Измерения недоступны.</p>
        <div :if={@live_action == :index} class="bs-infra-card">
          <.data_table
            id="links"
            base={@list}
            result={@result}
            empty="Ссылок не найдено"
          >
            <:heading>
              <th>Название и статус</th><th>Источник и канал</th><th>Кампания</th><th class="text-right">
                Визиты
              </th><th class="text-right">Заявки</th><th class="text-right">Конверсия</th><th>
                Действия
              </th>
            </:heading>
            <:row :let={items}>
              <tr :for={item <- items}>
                <td>
                  <.link
                    class="bs-link break-all"
                    navigate={
                      Page.path(with_period("#{@base}/#{item.id}", @period), @result, @result.page)
                    }
                  >{item.name}</.link><p>
                    {DateTime.to_date(item.inserted_at)} · {if item.archived,
                      do: "Архив",
                      else: "Активна"}
                  </p>
                </td>
                <td data-label="Источник и канал">
                  {item.tags["utm_source"]} · {item.tags["utm_medium"]}
                </td>
                <td data-label="Кампания">{item.tags["utm_campaign"]}</td>
                <td
                  :for={key <- [:visits, :leads, :conversion]}
                  data-label={%{visits: "Визиты", leads: "Заявки", conversion: "Конверсия"}[key]}
                  class="text-right tabular-nums"
                >
                  <.link
                    :if={key == :leads}
                    class="bs-link"
                    navigate={with_period("/leads?link_id=#{item.id}", @period)}
                  >{@stats[
                    item.id
                  ][key]}</.link>
                  <span :if={key != :leads}>{if @settings.tracking_enabled,
                    do: @stats[item.id][key],
                    else: "—"}</span>
                </td>
                <td>
                  <.actions item={item} base={@base} settings={@settings} />
                  <.button
                    :if={!item.archived}
                    phx-click="archive"
                    phx-value-id={item.id}
                    data-confirm="Убрать ссылку в архив? Переходы продолжат учитываться."
                  >Архивировать</.button>
                </td>
              </tr>
            </:row>
          </.data_table>
        </div>

        <.form
          :if={@live_action == :new}
          for={%{}}
          id="link-editor"
          phx-hook="DraftForm"
          phx-change="preview"
          phx-submit="save"
          class="bs-infra-card bs-infra-section grid gap-3 max-w-3xl"
        >
          <.input
            name="link[name]"
            label="Название"
            value={@attrs["name"]}
            required
            maxlength="150"
          />
          <.input
            name="link[destination]"
            label="Страница и раздел"
            type="select"
            options={Link.paths()}
            value={@attrs["destination"]}
          />
          <.input
            name="link[preset]"
            label="Шаблон"
            type="select"
            options={[
              {"Произвольный", "custom"},
              {"Telegram", "telegram"},
              {"VK", "vk"},
              {"Яндекс Директ", "direct"},
              {"Сайт франшизы", "site"}
            ]}
            value={@attrs["preset"]}
          />
          <p :if={@attrs["preset"] == "direct"}>Укажите числовой ID кампании Директа.</p>
          <p :if={@attrs["preset"] == "site"}>
            Источник — домен сайта, кампания — название франшизы. Содержание — delivest_sidebar или delivest_footer.
          </p>
          <.input
            :for={
              {key, label} <- [
                {"utm_source", "Источник"},
                {"utm_medium", "Канал"},
                {"utm_campaign", "Кампания"},
                {"utm_content", "Содержание"},
                {"utm_term", "Ключевое слово"},
                {"placement", "Место размещения"},
                {"comment", "Комментарий"}
              ]
            }
            name={"link[#{key}]"}
            label={label}
            value={@attrs[key]}
            required={key in ~w(utm_source utm_medium utm_campaign)}
            maxlength={Map.get(%{"comment" => 1000, "placement" => 150}, key, 300)}
          />
          <div :if={@preview} id="link-preview" class="break-all" aria-live="polite">
            <p>
              {Source.classify(@preview.tags, @preview)["label"]} · {@preview.tags["utm_medium"]} · {@preview.tags[
                "utm_campaign"
              ]}
            </p>
            <code>{Link.url(@preview, @settings.canonical_url)}</code>
          </div>
          <.button type="submit" variant="primary" phx-disable-with="Сохранение…">Сохранить</.button>
        </.form>
        <section
          :if={@live_action == :show}
          class="bs-infra-card bs-infra-section grid gap-3 break-all"
        >
          <h2>Статистика · {if @link.archived, do: "Архив", else: "Активна"}</h2>
          <dl class="bs-infra-facts">
            <div :for={
              {key, title} <- [
                views: "Просмотры",
                visits: "Визиты",
                opens: "Открытия формы",
                leads: "Заявки",
                conversion: "Конверсия"
              ]
            }>
              <dt>{title}</dt><dd>
                <.link
                  :if={key == :leads}
                  class="bs-link"
                  navigate={with_period("/leads?link_id=#{@link.id}", @period)}
                >{@stats[
                  key
                ]}</.link>
                <span :if={key != :leads}>{if @settings.tracking_enabled, do: @stats[key], else: "—"}</span>
              </dd>
            </div>
          </dl>
          <code>{Link.url(@link, @settings.canonical_url)}</code>
          <p :if={@link.placement}>Размещение · {@link.placement}</p><p :if={@link.comment}>
            {@link.comment}
          </p>
          <.link :if={@link.previous_id} class="bs-link" navigate={"#{@base}/#{@link.previous_id}"}>Предыдущая версия</.link>
          <.actions item={@link} base={@base} settings={@settings} />
          <.form
            for={%{}}
            id="rename-link"
            phx-submit="rename"
            phx-hook="DraftForm"
            data-revision={@link.name}
          >
            <.input name="name" label="Название" value={@link.name} required maxlength="150" />
            <.button type="submit">Переименовать</.button>
          </.form>
          <div class="flex flex-wrap gap-2">
            <.button navigate={"#{@base}/new?version=#{@link.id}"}>Создать версию</.button>
            <.button
              :if={!@link.archived}
              phx-click="archive"
              data-confirm="Убрать ссылку в архив? Переходы продолжат учитываться."
            >Архивировать</.button>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
