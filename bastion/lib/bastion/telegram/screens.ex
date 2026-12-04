defmodule Bastion.Telegram.Screens do
  @moduledoc "Texts and inline keyboards of the bot, in Telegram HTML."

  import Bastion.Telegram, only: [escape: 1]

  alias Bastion.{Alerts, Backups, Downtime, Health, Images, Instances, Telegram, Updates}
  alias Bastion.Instances.Instance
  alias Bastion.Telegram.FleetScreens
  alias BastionWeb.InstanceLive.Links

  @levels %{
    ok: "работает",
    warning: "есть предупреждения",
    down: "ошибки",
    offline: "агент не на связи",
    stopped: "выключен по плану",
    maintenance: "обслуживание",
    unknown: "нет данных"
  }

  @page_size 40

  @confirm %{
    "rollback" => "Вернуть образы, которые работали до обновления",
    "restart" => "Перезапустить",
    "stop" => "Выключить"
  }

  def confirm?(action), do: action == "update" or Map.has_key?(@confirm, action)

  def instances(instances \\ Instances.list_instances(), title \\ "Все франшизы", page \\ 0) do
    ordered = Enum.sort_by(instances, &String.downcase(&1.name))
    pages = max(1, ceil(length(ordered) / @page_size))
    page = min(page, pages - 1)

    now = DateTime.utc_now()

    rows =
      ordered
      |> Enum.slice(page * @page_size, @page_size)
      |> Enum.map(&[FleetScreens.franchise_button(&1, now)])

    pagination =
      [
        if(page > 0, do: {"Назад", "l:#{page - 1}"}),
        if(page + 1 < pages, do: {"Далее", "l:#{page + 1}"})
      ]
      |> Enum.reject(&is_nil/1)

    text = "<b>#{title}</b>"
    overview = [[{"Обзор", "fleet"}]]

    cond do
      rows == [] ->
        {text <> "\nФраншиз пока нет.", overview}

      title != "Все франшизы" ->
        text =
          if pages > 1,
            do: text <> "\nПоказаны первые #{@page_size}. Уточните запрос.",
            else: text

        {text, rows ++ [[{"Все франшизы", "l"}]]}

      pagination == [] ->
        {text, overview ++ rows}

      true ->
        {text <> " · #{page + 1}/#{pages}", overview ++ rows ++ [pagination]}
    end
  end

  def not_found(query) do
    {text, buttons} = instances()
    {"Не нашёл «#{escape(query)}».\n\n" <> text, buttons}
  end

  @doc "The short card of a site; `notice` is the result of a command sent from it."
  def instance(%Instance{} = instance, notice \\ nil) do
    health = Health.evaluate(instance)
    running = Instances.running_command(instance.id)
    {current, available} = Images.site_versions(instance)

    text =
      [
        "<b>#{escape(instance.name)}</b>\n",
        "<b>Состояние</b> · #{String.capitalize(label(health.level))}",
        notice,
        running && "#{Instances.action_label(running.action)}…",
        Alerts.muted?(instance) && "Без уведомлений до #{time(instance.muted_until)}",
        problems(health.problems),
        "<b>Delivest</b> · #{escape(current || "Нет данных о версии")}#{if available, do: " · доступна #{escape(available)}", else: ""}",
        facts(instance, health)
      ]
      |> Enum.reject(&(&1 in [nil, false, ""]))
      |> Enum.join("\n")

    update =
      if instance.online and is_nil(running) and "update" in instance.actions,
        do: "a:update:" <> instance.id

    {text, card_buttons(instance, update)}
  end

  @doc "Actions that are needed rarely."
  def more(%Instance{id: id} = instance) do
    power =
      if instance.stopped_at,
        do: {"Включить", "a:start:" <> id},
        else: {"Выключить", "a:stop:" <> id}

    backup =
      if Backups.supported?(instance), do: [{"Резервная копия", "a:backup:" <> id}], else: []

    {"<b>#{escape(instance.name)}</b> · ещё",
     [
       [{"Обновить Delivest", "a:update:" <> id}, {"Перезапустить", "a:restart:" <> id}],
       [power | backup],
       [mute_button(instance)],
       [{"Назад", "i:" <> id}]
     ]}
  end

  @doc "Everything the card leaves out: hosts, containers, checks, uptime and incidents."
  def details(%Instance{} = instance) do
    status = instance.status || %{}
    uptime = Downtime.summary(instance)

    incidents =
      instance.id
      |> Downtime.list_incidents(5)
      |> Enum.map(fn incident ->
        state = if incident.ended_at, do: "", else: " (идёт)"

        "• #{datetime(incident.started_at)}, " <>
          "#{Downtime.format_duration(Downtime.duration(incident))}#{state}" <>
          incident_problems(incident.problems)
      end)

    text =
      [
        "<b>#{escape(instance.name)}</b> · подробно",
        hosts(instance),
        "Агент #{escape(instance.agent_version || "—")}, " <>
          "#{if instance.online, do: "на связи", else: "не на связи"}, #{ago(instance.last_seen_at)}",
        instance.stopped_at && "⏸ Выключен по плану #{datetime(instance.stopped_at)}",
        section("Контейнеры", Enum.map(List.wrap(status["containers"]), &container/1)),
        section("Проверки", checks(instance)),
        section("Аптайм", Enum.map(Downtime.periods(), &uptime_line(&1, uptime))),
        section("Последние простои", incidents)
      ]
      |> Enum.reject(&(&1 in [nil, false]))
      |> Enum.join("\n")

    {text, [[{"Назад", "i:" <> instance.id}, {"🔄 Обновить", "x:" <> instance.id}]]}
  end

  def confirm(%Instance{} = instance, action) do
    {"#{confirm_text(instance, action)} <b>#{escape(instance.name)}</b>?",
     [[{"Да", "y:#{action}:#{instance.id}"}, {"✖️ Отмена", "i:" <> instance.id}]]}
  end

  defp confirm_text(instance, "update") do
    if Updates.backup_first?(instance),
      do: "Сделать бэкап, скачать новые образы и перезапустить",
      else: "Скачать новые образы и перезапустить"
  end

  defp confirm_text(_instance, action), do: @confirm[action]

  def notice(%{status: "ok", action: action}), do: "#{Instances.action_label(action)} — готово"
  def notice(%{action: action}), do: "#{Instances.action_label(action)} — ошибка"

  def command_result(%Instance{} = instance, command) do
    title = "#{escape(instance.name)}: #{Instances.action_label(command.action)}"

    by =
      if command.requested_by && not Telegram.private_chat?(),
        do: " (#{escape(command.requested_by)})",
        else: ""

    if command.status == "ok",
      do: "<b>#{title}</b> — готово#{by}",
      else: "<b>#{title}</b> — ошибка#{by}\n" <> pre(command.output, 1500)
  end

  def error_output(command), do: "<b>Подробности ошибки</b>\n" <> pre(command.output, 3500)

  defp label(level), do: Map.fetch!(@levels, level)

  def card_buttons(%Instance{} = instance, update) do
    bastion =
      {"Открыть в Бастионе", {:url, BastionWeb.Endpoint.url() <> "/instances/" <> instance.id}}

    [
      if(update, do: [{"Обновить Delivest", update}], else: []),
      [bastion],
      links(instance),
      [{"Все франшизы", "l"}]
    ]
    |> Enum.reject(&(&1 == []))
  end

  defp mute_button(instance) do
    if Alerts.muted?(instance),
      do: {"Включить уведомления", "cm:" <> instance.id},
      else: {"Выключить уведомления на час", "cm:" <> instance.id}
  end

  defp links(%Instance{hosts: hosts}) do
    [
      link("Админка", Links.server_url(hosts["admin"]) || Links.server_url(hosts["api"])),
      link("Сайт", Links.client_url(hosts["site"]))
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp link(label, url) when is_binary(url) do
    if String.contains?(URI.parse(url).host, "."), do: {label, {:url, url}}
  end

  defp link(_label, nil), do: nil

  defp facts(instance, health) do
    uptime = Downtime.summary(instance)

    [
      health.level == :offline && "был на связи #{ago(instance.last_seen_at)}",
      disk(instance.status || %{}),
      last_backup(instance),
      "аптайм 30 дн #{format_uptime(uptime[:month].uptime)}"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp last_backup(instance) do
    if Backups.supported?(instance) do
      case Enum.find(Backups.list(instance.id), &(&1.status == "ok")) do
        nil -> "бэкапов нет"
        backup -> "бэкап #{ago(backup.inserted_at)}"
      end
    end
  end

  defp problems([]), do: nil

  defp problems(problems),
    do: "\n" <> Enum.map_join(problems, "\n", &("• " <> escape(&1))) <> "\n"

  defp hosts(%Instance{hosts: hosts}) when map_size(hosts) > 0 do
    hosts
    |> Enum.sort()
    |> Enum.map_join(" · ", fn {kind, host} ->
      ~s(#{kind}: <a href="https://#{escape(host)}">#{escape(host)}</a>)
    end)
  end

  defp hosts(_instance), do: nil

  defp container(%{"service" => service, "state" => state} = container) do
    icon = if state == "running", do: "✅", else: "❌"

    revision =
      cond do
        container["version"] -> " v#{container["version"]}"
        container["revision"] -> " #{String.slice(container["revision"], 0, 7)}"
        true -> nil
      end

    "#{icon} #{escape(service)} — #{escape(container["status"] || state)}#{revision}"
  end

  defp container(%{"error" => error}), do: "" <> escape(error)
  defp container(_container), do: nil

  defp checks(instance) do
    internal = (instance.status || %{})["checks"] || %{}

    for kind <- ["api", "site"], internal[kind] || instance.external[kind] do
      "#{if kind == "api", do: "API", else: "Сайт"}: " <>
        "изнутри #{check(internal[kind])}, снаружи #{check(instance.external[kind])}"
    end
  end

  defp check(nil), do: "—"
  defp check(%{"ok" => true} = check), do: "#{check["status"]} · #{check["ms"]} мс"
  defp check(check), do: "" <> escape(to_string(check["status"] || check["error"]))

  defp disk(%{"disk" => %{"used_kb" => used, "total_kb" => total}}) when total > 0,
    do: "диск #{round(used / total * 100)}%"

  defp disk(_status), do: nil

  defp uptime_line(period, uptime) do
    %{uptime: percent, down_seconds: down} = uptime[period]
    line = "#{Downtime.format_period(period)}: #{format_uptime(percent)}"
    if down > 0, do: "#{line}, простой #{Downtime.format_duration(down)}", else: line
  end

  defp format_uptime(percent) when percent >= 100, do: "100%"
  defp format_uptime(percent), do: :erlang.float_to_binary(percent, decimals: 2) <> "%"

  defp incident_problems([]), do: ""
  defp incident_problems(problems), do: "\n  " <> escape(Enum.join(problems, "; "))

  defp section(_title, []), do: nil

  defp section(title, lines),
    do: Enum.join(["\n<b>#{title}</b>" | Enum.reject(lines, &is_nil/1)], "\n")

  defp pre(nil, _limit), do: ""

  defp pre(output, limit) do
    output = String.trim(output)

    output =
      if String.length(output) > limit,
        do: "…" <> String.slice(output, -limit, limit),
        else: output

    "<pre>#{escape(output)}</pre>"
  end

  defp ago(nil), do: "никогда"

  defp ago(at) do
    "#{Downtime.format_duration(DateTime.diff(DateTime.utc_now(), at))} назад"
  end

  defp time(at), do: Calendar.strftime(at, "%H:%M UTC")
  defp datetime(at), do: Calendar.strftime(at, "%d.%m %H:%M UTC")
end
