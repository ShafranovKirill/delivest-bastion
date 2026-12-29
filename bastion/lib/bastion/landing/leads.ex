defmodule Bastion.Landing.Leads do
  import Ecto.Query
  alias Bastion.{Landing, Repo}
  alias Bastion.Landing.{Lead, LeadChange, LeadDelivery, Source}

  def history(id), do: Repo.all(from c in LeadChange, where: c.lead_id == ^id, order_by: c.id)

  def change_status(%Lead{id: id, status: previous}, status, author)
      when status in ~w(new contacted qualified closed) and is_binary(author) do
    Repo.transaction(fn ->
      case Repo.one(from l in Lead, where: l.id == ^id, lock: "FOR UPDATE") do
        %Lead{status: ^status} = row ->
          row

        %Lead{status: ^previous} = row ->
          Repo.insert!(%LeadChange{
            lead_id: id,
            previous: previous,
            status: status,
            author: author
          })

          Repo.update!(Ecto.Changeset.change(row, status: status))

        _ ->
          Repo.rollback(:stale)
      end
    end)
  end

  def change_status(_, _, _), do: {:error, :invalid}

  def query(filters, search, sort) do
    direction = if sort == "desc", do: :asc, else: :desc
    q = from l in Lead, order_by: [{^direction, l.inserted_at}, {^direction, l.id}]

    q =
      if search == "",
        do: q,
        else:
          where(
            q,
            [l],
            fragment("strpos(lower(?), lower(?)) > 0", l.name, ^search) or
              fragment("strpos(lower(?), lower(?)) > 0", l.contact, ^search)
          )

    Enum.reduce(filters, q, &filter/2)
  end

  defp filter({"period", p}, q), do: where(q, [l], l.inserted_at >= ^Landing.period_start(p))

  defp filter({"visit", id}, q),
    do:
      where(
        q,
        [l],
        l.session_id in subquery(
          from e in Bastion.Landing.Event,
            where: e.id == ^id and e.event == "page_view",
            select: e.session_id
        )
      )

  defp filter({"status", s}, q), do: where(q, [l], l.status == ^s)
  defp filter({"link_id", id}, q), do: where(q, [l], l.link_id == ^id)

  defp filter({"intent", "other"}, q),
    do: where(q, [l], is_nil(l.intent) or l.intent not in ["pricing", "demo"])

  defp filter({"intent", i}, q), do: where(q, [l], l.intent == ^i)

  defp filter({"telegram", "none"}, q),
    do: where(q, [l], l.id not in subquery(from d in LeadDelivery, select: d.lead_id))

  defp filter({"telegram", s}, q),
    do:
      where(
        q,
        [l],
        l.id in subquery(from d in LeadDelivery, where: d.state == ^s, select: d.lead_id)
      )

  defp filter({key, value}, q) when key in ["source", "campaign"] do
    # Only needed while pre-snapshot writers are still being retired.
    legacy =
      Repo.all(from l in Lead, where: is_nil(l.snapshot), select: map(l, [:id, :attribution]))

    ids = for row <- legacy, Source.read(row)[key] == value, do: row.id

    if key == "source",
      do: where(q, [l], l.source == ^value or l.id in ^ids),
      else: where(q, [l], fragment("?->>'campaign'", l.snapshot) == ^value or l.id in ^ids)
  end

  def states(rows) do
    ids = Enum.map(rows, & &1.id)

    Repo.all(
      from d in LeadDelivery,
        where: d.lead_id in ^ids,
        distinct: true,
        select: {d.lead_id, d.state}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end
end
