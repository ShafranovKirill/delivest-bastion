defmodule Bastion.Monitoring do
  @moduledoc "Transitions are serialized per scope in the transaction storing the measurement."
  import Ecto.Query
  alias Bastion.{Repo, Nodes, Instances.Instance, Maintenance, Fleet}
  alias Bastion.Checks.Minute
  alias Bastion.Monitoring.{Incident, Event, Delivery, Outbox}

  def silence(%Instance{} = i, now) do
    cond do
      i.desired_state == "stopped" or i.stopped_at != nil -> "Плановая остановка"
      Maintenance.active?(i, now) -> "Обслуживание до #{i.maintenance_until}"
      i.muted_until && DateTime.after?(i.muted_until, now) -> "Тишина до #{i.muted_until}"
      true -> nil
    end
  end

  def silence(n, now) do
    if n.maintenance && n.silenced_until && DateTime.after?(n.silenced_until, now),
      do: "Обслуживание до #{n.silenced_until}"
  end

  def record(%{state: "superseded"}), do: :ok

  def record(c) do
    now = c.finished_at

    target =
      if c.kind == "node", do: Nodes.get_node(c.target_id), else: Repo.get(Instance, c.target_id)

    if target && !silence(target, now) do
      complete = c.state == "complete"

      warning(
        "coverage:" <> c.target_id,
        target.name,
        if(!complete, do: "Нет результата проверки · #{c.state}"),
        now
      )

      if complete do
        warnings(c, target, now)
        availability(c, target, now)
      end
    end
  end

  defp warnings(%{kind: "node", facts: f}, node, now) do
    if f["link"] == "pong" do
      warning(
        "heartbeat:" <> node.id,
        node.name,
        if(f["heartbeat"] == "stale", do: "Нет свежих метрик"),
        now,
        f["last_seen_at"]
      )
    end

    if Fleet.node_resources(node, now).fresh do
      warning(
        "disk:" <> node.id,
        node.name,
        Enum.find(Fleet.node_resources(node, now).warnings, &String.contains?(&1, "диске")),
        now
      )
    end
  end

  defp warnings(c, i, now) do
    for {k, %{"cert_expires_at" => expiry}} when is_binary(expiry) <- c.facts["external"] || %{},
        {:ok, at, _} <- [DateTime.from_iso8601(expiry)] do
      warning(
        "cert:" <> k <> ":" <> i.id,
        i.name,
        if(DateTime.diff(at, now) < 14 * 86400, do: "Сертификат #{k} до #{expiry}"),
        now
      )
    end

    if i.transport == "agent" do
      if i.last_seen_at do
        warning(
          "agent:" <> i.id,
          i.name,
          if(Bastion.Health.stale?(i, now), do: "Нет свежего ответа Agent"),
          now,
          DateTime.to_iso8601(i.last_seen_at)
        )
      end

      case get_in(i.status || %{}, ["disk"]) do
        %{"used_kb" => u, "total_kb" => t} when is_number(u) and is_number(t) and t > 0 ->
          warning("disk:" <> i.id, i.name, if(u / t >= 0.9, do: "Мало места на диске"), now)

        _ ->
          :ok
      end
    end
  end

  def warning(scope, name, reason, now, last \\ nil) do
    old = lock(scope)

    facts = %{
      "name" => name,
      "reason" => reason,
      "last" => last,
      "issues" => if(reason, do: %{scope => reason}, else: %{})
    }

    persist(scope, old, facts, now, 0)
  end

  defp lock(scope) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [scope])
    Repo.one(from i in Incident, where: i.scope == ^scope and is_nil(i.ended_at))
  end

  # Management can return before the public checks finish. Reuse an unclaimed
  # recovery in this minute so a newly observed failure becomes one change.
  defp pending_recovery(_, %{node_id: nil}), do: nil

  defp pending_recovery(scope, c) do
    cutoff = DateTime.add(c.finished_at, -12)

    recent =
      Repo.one(
        from i in Incident,
          where: i.scope == ^scope and i.ended_at >= ^c.minute and i.ended_at > ^cutoff,
          order_by: [desc: i.id],
          limit: 1
      )

    if recent do
      event =
        Repo.one!(
          from e in Event,
            where: e.incident_id == ^recent.id and e.version == ^recent.version,
            lock: "FOR UPDATE"
        )

      unless Repo.exists?(from d in Delivery, where: d.event_id == ^event.id and d.attempts > 0),
        do: recent
    end
  end

  defp availability(c, target, now) do
    scope = "availability:" <> (c.node_id || c.target_id)
    old = lock(scope) || pending_recovery(scope, c)
    prior = if old, do: old.facts, else: %{}
    node = if c.node_id, do: Nodes.get_node(c.node_id)

    members =
      if node do
        for p <- Nodes.list_placements(node.id), p.state == "active", do: {p.instance, p.revision}
      else
        [{target, 0}]
      end

    ids = Enum.map(members, fn {i, _} -> i.id end) ++ List.wrap(c.node_id)

    rows =
      Repo.all(
        from r in Minute,
          where: r.minute == ^c.minute and r.target_id in ^ids and r.state == "complete"
      )
      |> Map.new(&{&1.target_id, &1})

    rows = Map.put(rows, c.target_id, c)
    link = rows[c.node_id]
    previous = prior["issues"] || %{}

    link =
      if link && link.revision == node.credential_revision &&
           link.facts["session"] == node.probe_session,
         do: link

    management =
      cond do
        !node ->
          nil

        !link || link.revision != node.credential_revision || silence(node, now) != nil ->
          previous[node.id]

        link.facts["link"] in ["registration", "revoked"] or
            (link.facts["heartbeat"] == "starting" and link.facts["link"] != "pong") ->
          previous[node.id]

        link.facts["link"] == "pong" ->
          nil

        link.facts["mode"] == "heartbeat_only" ->
          if link.facts["heartbeat"] == "stale", do: "Нет связи с нодой · просрочен heartbeat"

        link.facts["link"] == "timeout" ->
          "Нет связи с нодой · нет ответа за 10 с"

        true ->
          "Нет связи с нодой · канал отключён"
      end

    sites =
      Map.new(members, fn {i, revision} ->
        row = rows[i.id]

        info =
          cond do
            silence(i, now) ->
              %{"state" => silence(i, now)}

            !row || row.node_id != c.node_id || row.revision != revision || row.facts["stopped"] ||
                row.facts["maintenance"] ->
              %{"state" => "Нет свежего замера"}

            true ->
              site(row)
          end

        {i.id,
         Map.merge(info, %{
           "name" => i.name,
           "revision" => revision,
           "down_since" => i.down_since && DateTime.to_iso8601(i.down_since)
         })}
      end)

    issues =
      Enum.reduce(sites, %{}, fn {id, s}, acc ->
        reason = if s["checked"], do: s["failure"], else: previous[id]
        if reason, do: Map.put(acc, id, reason), else: acc
      end)

    sites =
      Map.new(sites, fn {id, s} ->
        start =
          if issues[id],
            do:
              get_in(prior, ["sites", id, "since"]) || s["down_since"] || DateTime.to_iso8601(now)

        {id, Map.put(s, "since", start)}
      end)

    issues = if management, do: Map.put(issues, node.id, management), else: issues

    departed = Map.keys(previous) -- (Map.keys(sites) ++ List.wrap(c.node_id))

    facts = %{
      "name" => (node || target).name,
      "node" => c.node_id,
      "sites" => sites,
      "departed" => if(old && old.ended_at, do: prior["departed"], else: departed),
      "issues" => issues,
      "management" => management,
      "link" => if(link, do: link.facts["link"]),
      "last" => last_response(link, node || target)
    }

    persist(scope, old, facts, now, if(node, do: 12, else: 0))
  end

  defp last_response(%{facts: %{"link" => "pong"}, finished_at: at}, _),
    do: DateTime.to_iso8601(at)

  defp last_response(_, target),
    do: target.last_seen_at && DateTime.to_iso8601(target.last_seen_at)

  defp site(row) do
    ext = row.facts["external"]
    summary = "Витрина — #{service(ext["site"])} · API — #{service(ext["api"])}"

    %{
      "checked" => true,
      "state" => summary,
      "failure" => if(!(ext["site"]["ok"] && ext["api"]["ok"]), do: summary)
    }
  end

  defp service(%{"ok" => true}), do: "работает"
  defp service(%{"status" => 200}), do: "приложение не готово (HTTP 200)"
  defp service(%{"status" => n}) when is_integer(n), do: "HTTP #{n}"
  defp service(%{"reason" => "unconfigured"}), do: "Проверка не настроена"
  defp service(%{"reason" => r}) when r in ~w(timeout dns tls connection transport), do: r
  defp service(_), do: "нет ответа"

  defp revisions(facts) do
    for {id, s} <- facts["sites"] || %{}, facts["issues"][id], into: %{}, do: {id, s["revision"]}
  end

  defp persist(scope, old, facts, now, delay) do
    now = DateTime.from_unix!(DateTime.to_unix(now, :microsecond), :microsecond)
    resolved = facts["issues"] == %{}

    cond do
      !old && resolved ->
        :ok

      old && delay > 0 && (!resolved || old.ended_at != nil) && merge_pending(old, facts, now) ->
        :ok

      old && old.facts["issues"] == facts["issues"] && revisions(old.facts) == revisions(facts) ->
        :ok

      true ->
        kind =
          cond do
            !old -> "opened"
            resolved -> "resolved"
            true -> "changed"
          end

        version = if old, do: old.version + 1, else: 1
        base = old || %Incident{scope: scope, started_at: now}

        incident =
          base
          |> Ecto.Changeset.change(
            version: version,
            facts: facts,
            ended_at: if(resolved, do: now)
          )
          |> Repo.insert_or_update!()

        event =
          Repo.insert!(%Event{
            incident_id: incident.id,
            version: version,
            at: now,
            kind: kind,
            facts: facts,
            text: message(incident, kind, facts, now, old && old.facts)
          })

        Outbox.enqueue(event, delay)
    end
  end

  # Only an unclaimed aggregate can absorb related checks. Never extend its deadline.
  defp merge_pending(old, facts, now) do
    event =
      Repo.one!(
        from e in Event,
          where: e.incident_id == ^old.id and e.version == ^old.version,
          lock: "FOR UPDATE"
      )

    if DateTime.diff(now, event.at, :millisecond) < 12000 and
         Minute.floor_time(now) == Minute.floor_time(event.at) and
         !Repo.exists?(from d in Delivery, where: d.event_id == ^event.id and d.attempts > 0) do
      prev = Repo.get_by(Event, incident_id: old.id, version: old.version - 1)
      reopening = event.kind == "resolved" and facts["issues"] != %{}
      kind = if reopening, do: "changed", else: event.kind

      old
      |> Ecto.Changeset.change(facts: facts, ended_at: if(!reopening, do: old.ended_at))
      |> Repo.update!()

      event
      |> Ecto.Changeset.change(
        facts: facts,
        kind: kind,
        text: message(old, kind, facts, event.at, prev && prev.facts)
      )
      |> Repo.update!()

      true
    else
      false
    end
  end

  defp message(i, kind, f, at, before) do
    sites = f["sites"] || %{}
    bad = Enum.filter(sites, fn {id, _} -> f["issues"][id] end) |> Enum.sort()
    good = Enum.count(sites, fn {_, s} -> s["checked"] && !s["failure"] end)
    restored = not is_nil(before && before["management"]) and is_nil(f["management"])

    title =
      cond do
        kind == "resolved" and f["departed"] not in [nil, []] ->
          "Изменилось размещение · #{f["name"]} · проверка продолжится на новой ноде"

        kind == "resolved" ->
          "🟢 #{f["name"]} · восстановлено за #{DateTime.diff(at, i.started_at)} с"

        f["reason"] ->
          "⚠️ #{f["name"]} · #{f["reason"]}"

        f["management"] ->
          "🔴 Нода #{f["name"]} · #{f["management"]}"

        length(bad) > 1 ->
          "🔴 Нода #{f["name"]} · Групповой сбой сервисов"

        true ->
          "🔴 Франшиза #{elem(hd(bad), 1)["name"]}"
      end

    details =
      for {id, s} <- Enum.take(bad, 5),
          do:
            "#{String.slice(s["name"], 0, 80)} · #{f["issues"][id]} · с #{s["since"]}#{if !s["checked"], do: " (последний известный отказ)", else: ""}"

    [
      title,
      if(kind == "changed" && f["departed"] not in [nil, []], do: "Изменилось размещение"),
      if(restored, do: "Управление восстановлено"),
      if(kind == "changed" and bad != [] and restored,
        do: "Отказ публичных сервисов продолжается"
      ),
      if(f["link"] == "pong", do: "Нода #{f["name"]} отвечает"),
      if(map_size(sites) > 0,
        do:
          "Отказы #{length(bad)} из #{map_size(sites)}. Публичные приложения отвечают: #{good}. Без свежей проверки: #{map_size(sites) - good - length(bad)}."
      ),
      details,
      "Начало #{Fleet.time(i.started_at)} · #{Fleet.time(at)}",
      "Последний ответ: #{f["last"] || "нет данных"}",
      "Открыть инцидент #{BastionWeb.Endpoint.url()}/monitoring/incidents/#{i.id}"
    ]
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end
end
