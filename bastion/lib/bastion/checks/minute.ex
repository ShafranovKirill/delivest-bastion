defmodule Bastion.Checks.Minute do
  use Ecto.Schema
  import Ecto.Query
  alias Bastion.{Repo, Nodes.Node, Nodes.Placement, Instances.Instance}
  alias Bastion.Checks.{Probe, Reconcile}

  schema "minute_checks" do
    field :kind, :string
    field :target_id, :binary_id
    field :node_id, :binary_id
    field :revision, :integer
    field :minute, :utc_datetime
    field :state, :string
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
    field :duration_ms, :integer
    field :facts, :map
  end

  def floor_time(now), do: %{DateTime.truncate(now, :second) | second: 0}

  def plan(now) do
    minute = floor_time(now)

    {:ok, result} =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(29122026)")
        previous = Repo.one(from c in "check_cycles", select: type(max(c.minute), :utc_datetime))

        if previous && DateTime.compare(previous, minute) != :lt do
          []
        else
          {_, missed} =
            Repo.update_all(
              from(c in __MODULE__,
                where: c.minute < ^minute and c.state in ["pending", "running"],
                select: c
              ),
              set: [state: "missed", finished_at: now]
            )

          Enum.each(missed, &Bastion.Monitoring.record/1)

          if previous do
            gap = DateTime.diff(minute, previous) > 60

            Bastion.Monitoring.warning(
              "scheduler",
              "Bastion",
              if(gap, do: "Пропущен цикл мониторинга"),
              now
            )

            Repo.query!(
              "INSERT INTO check_cycles (minute,state) SELECT generate_series($1::timestamp + interval '1 minute', $2::timestamp - interval '1 minute', interval '1 minute'), 'missed'",
              [DateTime.to_naive(previous), DateTime.to_naive(minute)]
            )
          end

          nodes =
            Repo.all(
              from n in Node,
                select: %{
                  target_id: n.id,
                  node_id: n.id,
                  revision: n.credential_revision,
                  kind: "node"
                }
            )

          sites =
            Repo.all(
              from i in Instance,
                left_join: p in Placement,
                on: p.instance_id == i.id and p.state == "active",
                select: %{
                  target_id: i.id,
                  node_id: p.node_id,
                  revision: coalesce(p.revision, 0),
                  kind: "instance"
                }
            )

          targets = Enum.map(nodes ++ sites, &Map.merge(&1, %{minute: minute, state: "pending"}))

          Repo.insert_all("check_cycles", [
            %{minute: DateTime.to_naive(minute), expected: length(targets), state: "planned"}
          ])

          {_, checks} = Repo.insert_all(__MODULE__, targets, returning: true)

          jobs =
            Enum.map(checks, fn c ->
              Probe.new(%{id: c.id},
                queue: if(c.kind == "node", do: :node_checks, else: :public_checks)
              )
            end)

          Oban.insert_all([Reconcile.new(%{}, scheduled_at: DateTime.add(minute, 15)) | jobs])
          prune(minute)
          checks
        end
      end)

    result
  end

  defp prune(minute) do
    cutoff = DateTime.add(minute, -30, :day)
    Repo.delete_all(from c in __MODULE__, where: c.minute < ^cutoff)
    Repo.delete_all(from c in "check_cycles", where: c.minute < type(^cutoff, :utc_datetime))
  end
end
