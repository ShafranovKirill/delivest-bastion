defmodule Bastion.Landing.Link do
  use Ecto.Schema
  import Ecto.Changeset, except: [change: 2]
  import Ecto.Query
  alias Bastion.Repo
  alias Bastion.Landing.{Event, Lead}

  @keys ~w(utm_source utm_medium utm_campaign utm_content utm_term)
  @paths ~w(/ /#app /#launch /#operations /#delivery /#growth /#tariffs /#contacts)
  schema "landing_links" do
    field :code, :string
    field :previous_id, :integer
    field :name, :string
    field :destination, :string, default: "/"
    field :tags, :map, default: %{}
    field :placement, :string
    field :comment, :string
    field :archived, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def paths, do: @paths
  def keys, do: @keys

  def draft(old \\ nil) do
    fields =
      if old, do: Map.take(old, [:name, :destination, :tags, :placement, :comment]), else: %{}

    struct!(__MODULE__, fields)
    |> Map.merge(%{
      previous_id: old && old.id,
      code: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    })
  end

  def change(link, attrs) do
    tags =
      for key <- @keys,
          value = attrs[key],
          is_binary(value),
          String.trim(value) != "",
          into: %{},
          do: {key, String.trim(value)}

    cs =
      link
      |> cast(attrs, [:name, :destination, :placement, :comment])
      |> put_change(:tags, tags)
      |> validate_required([:name, :destination])
      |> validate_inclusion(:destination, @paths)
      |> validate_length(:name, max: 150)
      |> validate_length(:placement, max: 150)
      |> validate_length(:comment, max: 1000)
      |> unique_constraint(:code)

    Enum.reduce(@keys, cs, fn key, acc ->
      if byte_size(tags[key] || "") > 300 or
           (key in ~w(utm_source utm_medium utm_campaign) and !tags[key]),
         do: add_error(acc, :tags, "Заполните источник, канал и кампанию. До 300 байт на метку."),
         else: acc
    end)
  end

  def url(link, canonical) do
    params = [{"dl_ref", link.code} | for(k <- @keys, link.tags[k], do: {k, link.tags[k]})]
    %URI{host: host, port: port} = URI.parse(canonical)

    URI.to_string(%URI{
      scheme: "https",
      host: host,
      port: port,
      path: "/",
      query: URI.encode_query(params),
      fragment: URI.parse(link.destination).fragment
    })
  end

  def get(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} when n in 1..9_223_372_036_854_775_807 -> Repo.get(__MODULE__, n)
      _ -> nil
    end
  end

  def get(_), do: nil

  def rename(link, name),
    do:
      link
      |> cast(%{name: name}, [:name])
      |> validate_required(:name)
      |> validate_length(:name, max: 150)
      |> Repo.update()

  def archive(link), do: link |> Ecto.Changeset.change(archived: true) |> Repo.update()

  def search(q, sort) do
    pattern = "%#{q}%"
    direction = if sort == "desc", do: :desc, else: :asc

    from l in __MODULE__,
      where: ilike(l.name, ^pattern),
      order_by: [{^direction, l.name}, desc: l.id]
  end

  defp during(query, nil), do: query
  defp during(query, since), do: where(query, [r], r.inserted_at >= ^since)

  def stats(ids, period \\ nil) do
    since = if period, do: Bastion.Landing.period_start(period)
    events = during(Event, since)
    requests = during(Lead, since)
    views = from e in events, where: e.link_id in ^ids and e.event == "page_view"

    traffic =
      Repo.all(
        from e in views,
          group_by: e.link_id,
          select: {e.link_id, {count(), count(e.session_id, :distinct)}}
      )
      |> Map.new()

    opens =
      Repo.all(
        from e in events,
          where: e.link_id in ^ids and e.event == "lead_open",
          group_by: e.link_id,
          select: {e.link_id, count()}
      )
      |> Map.new()

    leads =
      Repo.all(
        from l in requests,
          where: l.link_id in ^ids,
          group_by: l.link_id,
          select: {l.link_id, count()}
      )
      |> Map.new()

    converted =
      Repo.all(
        from e in views,
          join: l in ^requests,
          on: l.session_id == e.session_id and l.link_id == e.link_id,
          group_by: e.link_id,
          select: {e.link_id, count(e.session_id, :distinct)}
      )
      |> Map.new()

    for id <- ids, into: %{} do
      {v, s} = Map.get(traffic, id, {0, 0})

      {id,
       %{
         views: v,
         visits: s,
         opens: opens[id] || 0,
         leads: leads[id] || 0,
         conversion: Bastion.Landing.Reports.conversion(converted[id] || 0, s)
       }}
    end
  end
end
