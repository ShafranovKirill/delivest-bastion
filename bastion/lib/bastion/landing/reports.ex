defmodule Bastion.Landing.Reports do
  import Ecto.Query
  alias Bastion.{Landing, Repo}
  alias Bastion.Landing.{Event, Lead, Source}

  def conversion(_, 0), do: "—"
  def conversion(n, total), do: "#{Float.round(100 * n / total, 1)}%"

  defp views(since),
    do: from(e in Event, where: e.event == "page_view" and e.inserted_at >= ^since)

  def summary(period) do
    since = Landing.period_start(period)
    views = views(since)
    leads = from l in Lead, where: l.inserted_at >= ^since

    {count, sessions} =
      Repo.one(from e in views, select: {count(), count(e.session_id, :distinct)})

    converted =
      Repo.one(
        from e in views,
          join: l in ^leads,
          on: l.session_id == e.session_id,
          select: count(e.session_id, :distinct)
      )

    days =
      Repo.all(
        from e in views,
          group_by: fragment("date(? + interval '3 hours')", e.inserted_at),
          select:
            {type(fragment("date(? + interval '3 hours')", e.inserted_at), :date), count(),
             count(e.session_id, :distinct)},
          order_by: [desc: fragment("date(? + interval '3 hours')", e.inserted_at)]
      )

    %{
      views: count,
      sessions: sessions,
      leads: Repo.aggregate(leads, :count),
      converted_sessions: converted,
      conversion: conversion(converted, sessions),
      days: days
    }
  end

  def sources(period) do
    since = Landing.period_start(period)
    traffic = grouped(views(since))
    leads = grouped(from l in Lead, where: l.inserted_at >= ^since)

    for source <- Enum.uniq(Map.keys(traffic) ++ Map.keys(leads)) do
      visits = Map.get(traffic, source, %{})
      requests = Map.get(leads, source, %{})
      n = map_size(visits)
      converted = Enum.count(visits, fn {session, _} -> Map.has_key?(requests, session) end)

      %{
        source: source,
        views: Enum.sum(Map.values(visits)),
        sessions: n,
        leads: Enum.sum(Map.values(requests)),
        conversion: conversion(converted, n)
      }
    end
  end

  # Snapshot rows stay grouped in SQL. Only historical rows need the legacy classifier.
  defp grouped(query) do
    current =
      Repo.all(
        from r in query,
          where: not is_nil(r.snapshot),
          group_by: [r.source, r.session_id],
          select: {r.source, r.session_id, count()}
      )

    old =
      Repo.all(
        from r in query, where: is_nil(r.snapshot), select: map(r, [:session_id, :attribution])
      )

    Enum.reduce(
      current ++ Enum.map(old, &{Source.read(&1)["source"], &1.session_id, 1}),
      %{},
      fn {source, id, n}, acc ->
        Map.update(acc, source, %{id => n}, &Map.update(&1, id, n, fn v -> v + n end))
      end
    )
  end

  def visits(period, page) do
    since = Landing.period_start(period)

    sessions =
      from e in views(since),
        group_by: e.session_id,
        select: %{session_id: e.session_id, id: min(e.id), views: count()}

    leads =
      from l in Lead,
        where: l.inserted_at >= ^since,
        group_by: l.session_id,
        select: %{session_id: l.session_id, n: count()}

    direction = if page.sort == "desc", do: :asc, else: :desc

    q =
      from s in subquery(sessions),
        join: e in Event,
        on: e.id == s.id,
        left_join: l in subquery(leads),
        on: l.session_id == s.session_id,
        order_by: [{^direction, e.inserted_at}, {^direction, e.id}],
        select: %{
          id: e.id,
          time: e.inserted_at,
          snapshot: e.snapshot,
          attribution: e.attribution,
          views: s.views,
          leads: coalesce(l.n, 0)
        }

    if page.q == "" do
      q
    else
      legacy =
        Repo.all(
          from e in views(since), where: is_nil(e.snapshot), select: map(e, [:id, :attribution])
        )

      term = String.downcase(page.q)

      ids =
        for row <- legacy, String.contains?(String.downcase(Source.label(row)), term), do: row.id

      where(
        q,
        [_, e],
        fragment("strpos(lower(?->>'label'),lower(?)) > 0", e.snapshot, ^page.q) or e.id in ^ids
      )
    end
  end
end
