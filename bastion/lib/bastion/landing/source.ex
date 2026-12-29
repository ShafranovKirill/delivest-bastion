defmodule Bastion.Landing.Source do
  @moduledoc "Immutable attribution at ingestion. Legacy rows never resolve public codes."
  import Ecto.Query
  alias Bastion.Landing.{Link, Event, Lead}
  alias Bastion.Repo

  def clean(raw) do
    raw =
      for {k, v} <- raw,
          is_binary(v),
          value = String.replace(v, ~r/[[:cntrl:]]/u, "") |> String.trim(),
          value != "",
          into: %{},
          do: {k, value}

    case URI.new(raw["referrer"] || "") do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["https", "http"] and is_binary(host) and host != "" ->
        host = String.downcase(host) |> String.trim_trailing(".")

        if host in [
             "delivest.ru",
             "www.delivest.ru",
             URI.parse(Bastion.Landing.settings().canonical_url).host
           ],
           do: Map.delete(raw, "referrer"),
           else: Map.put(raw, "referrer", scheme <> "://" <> host)

      _ ->
        Map.delete(raw, "referrer")
    end
  end

  def attach(data, raw) do
    raw = clean(raw)

    raw =
      if raw["first_session_id"] && !Bastion.Landing.settings().tracking_enabled,
        do: Map.delete(raw, "first_session_id"),
        else: raw

    link = if raw["dl_ref"], do: Repo.get_by(Link, code: raw["dl_ref"])
    snap = classify(raw, link)

    snap =
      if data["request_id"] && raw["first_session_id"] do
        first =
          Repo.one(
            from e in Event,
              where: e.event == "page_view" and e.session_id == ^raw["first_session_id"],
              order_by: [asc: e.inserted_at, asc: e.id],
              limit: 1
          )

        if first, do: Map.put(snap, "first_label", label(first)), else: snap
      else
        snap
      end

    Map.merge(data, %{
      "attribution" => raw,
      "source" => snap["source"],
      "snapshot" => snap,
      "link_id" => link && link.id
    })
  end

  def read(%{snapshot: %{} = snap}), do: snap
  def read(row), do: classify(clean(row.attribution))
  def label(row), do: read(row)["label"]

  def classify(raw, link \\ nil) do
    tags = if link, do: link.tags, else: raw
    site = tags["utm_source"]
    campaign = tags["utm_campaign"]
    medium = tags["utm_medium"]
    content = tags["utm_content"]
    placement = %{"delivest_sidebar" => "Сайдбар", "delivest_footer" => "Подвал сайта"}[content]
    host = if raw["referrer"], do: URI.parse(raw["referrer"]).host

    {fallback, channel, reason} =
      cond do
        raw["yclid"] -> {"yandex", "cpc", "yclid"}
        host -> refer(host)
        true -> {"Прямой / источник неизвестен", nil, "direct"}
      end

    franchise = medium == "referral" && campaign && site && placement
    source = site || fallback

    reason =
      cond do
        link -> "link"
        franchise -> "franchise"
        site -> "utm"
        true -> reason
      end

    label =
      if franchise, do: Enum.join(Enum.uniq([campaign, site, placement]), " · "), else: source

    %{
      "version" => 1,
      "reason" => reason,
      "label" => label,
      "source" => source,
      "medium" => medium || channel,
      "campaign" => campaign,
      "placement" => (link && link.placement) || (franchise && content) || nil,
      "link_name" => link && link.name,
      "mismatch" => link != nil and Map.take(raw, Link.keys()) != link.tags
    }
  end

  defp refer(host) do
    known = [
      {"google.com", "Google", "search"},
      {"google.ru", "Google", "search"},
      {"yandex.ru", "Яндекс", "search"},
      {"vk.com", "VK", "social"},
      {"vk.ru", "VK", "social"},
      {"t.me", "Telegram", "social"}
    ]

    case Enum.find(known, fn {domain, _, _} ->
           host == domain or String.ends_with?(host, "." <> domain)
         end) do
      nil -> {host, "referral", "referrer"}
      {_, name, channel} -> {name, channel, "referrer"}
    end
  end

  def backfill do
    for schema <- [Event, Lead], do: batch(schema)
  end

  defp batch(schema) do
    rows = Repo.all(from r in schema, where: is_nil(r.source), order_by: r.id, limit: 500)

    for row <- rows do
      snap = read(row)

      Repo.update_all(from(r in schema, where: r.id == ^row.id and is_nil(r.source)),
        set: [source: snap["source"], snapshot: snap]
      )
    end

    if length(rows) == 500, do: batch(schema)
  end
end
