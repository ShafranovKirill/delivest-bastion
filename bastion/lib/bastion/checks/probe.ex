defmodule Bastion.Checks.Probe do
  use Oban.Worker, queue: :public_checks, max_attempts: 1
  import Ecto.Query
  alias Bastion.{Repo, Instances, Nodes.Node, Nodes.Placement}
  alias Bastion.Checks.{Minute, External, Ping, Worker}

  @impl true
  def perform(%{args: %{"recheck" => kind, "target" => id}}),
    do: recheck(kind, id, DateTime.utc_now())

  def perform(%{args: %{"id" => id}}), do: run(id)

  def schedule(kind, id, at) do
    new(%{recheck: kind, target: id},
      scheduled_at: at,
      queue: if(kind == "node", do: :node_checks, else: :public_checks)
    )
    |> Oban.insert!()
  end

  def recheck(kind, id, at) do
    target = if kind == "node", do: Repo.get(Node, id), else: Instances.get_instance(id)

    if target && !Bastion.Monitoring.silence(target, at) do
      placement = if kind == "instance", do: Bastion.Nodes.placement_for(id)

      {node_id, revision} =
        cond do
          kind == "node" -> {id, target.credential_revision}
          placement -> {placement.node_id, placement.revision}
          true -> {nil, 0}
        end

      check = %Minute{
        kind: kind,
        target_id: id,
        node_id: node_id,
        revision: revision,
        minute: Minute.floor_time(at),
        started_at: at,
        state: "complete"
      }

      facts = measure(check)
      now = DateTime.utc_now()

      Repo.transaction(fn ->
        if current?(check, facts) do
          Bastion.Monitoring.record(%{check | facts: facts, finished_at: now})

          if kind == "instance",
            do:
              Worker.record(
                Instances.get_instance(id),
                facts["external"],
                DateTime.truncate(now, :second)
              )
        end
      end)
    end

    :ok
  end

  def run(id, clock \\ &DateTime.utc_now/0) do
    now = clock.()
    minute = Minute.floor_time(now)

    claim =
      from c in Minute,
        where: c.id == ^id and c.minute == ^minute and c.state == "pending",
        select: c

    case Repo.update_all(claim, set: [state: "running", started_at: now]) do
      {1, [check]} -> execute(check, clock)
      _ -> :ok
    end
  end

  defp execute(c, clock) do
    started = System.monotonic_time(:millisecond)
    facts = measure(c)
    now = clock.()
    duration = System.monotonic_time(:millisecond) - started

    {:ok, _} =
      Repo.transaction(fn ->
        state =
          cond do
            Minute.floor_time(now) != c.minute -> "missed"
            not current?(c, facts) -> "superseded"
            true -> "complete"
          end

        query = from r in Minute, where: r.id == ^c.id and r.state == "running"

        {count, _} =
          Repo.update_all(query,
            set: [state: state, finished_at: now, duration_ms: duration, facts: facts]
          )

        if count == 1,
          do: Bastion.Monitoring.record(%{c | state: state, facts: facts, finished_at: now})

        if count == 1 and state == "complete" and c.kind == "instance" do
          Worker.record(
            Instances.get_instance(c.target_id),
            facts["external"],
            DateTime.truncate(now, :second)
          )
        end
      end)

    :ok
  rescue
    error ->
      Repo.transaction(fn ->
        now = clock.()

        {count, _} =
          Repo.update_all(from(r in Minute, where: r.id == ^c.id and r.state == "running"),
            set: [state: "worker_error", finished_at: now]
          )

        if count == 1,
          do: Bastion.Monitoring.record(%{c | state: "worker_error", finished_at: now})
      end)

      reraise error, __STACKTRACE__
  end

  defp measure(%{kind: "node"} = c) do
    case Repo.get(Node, c.target_id) do
      nil -> %{}
      node -> Ping.run(node, c.started_at)
    end
  end

  defp measure(c) do
    case Instances.get_instance(c.target_id) do
      nil ->
        %{}

      i ->
        stopped = i.desired_state == "stopped" or not is_nil(i.stopped_at)

        %{
          "stopped" => stopped,
          "maintenance" => Bastion.Maintenance.active?(i, c.started_at),
          "external" => if(stopped, do: %{}, else: External.run(i.hosts || %{}))
        }
    end
  end

  defp current?(%{kind: "node"} = c, facts) do
    n = Repo.one(from n in Node, where: n.id == ^c.target_id, lock: "FOR UPDATE")

    not is_nil(n) and n.credential_revision == c.revision and n.probe_session == facts["session"] and
      (is_nil(n.credential_revoked_at) or facts["link"] == "revoked")
  end

  defp current?(c, _) do
    instance =
      Repo.one(from i in Instances.Instance, where: i.id == ^c.target_id, lock: "FOR UPDATE")

    placement =
      Repo.one(
        from p in Placement,
          where: p.instance_id == ^c.target_id and p.state == "active",
          lock: "FOR UPDATE",
          select: {p.node_id, p.revision}
      )

    not is_nil(instance) and (placement || {nil, 0}) == {c.node_id, c.revision}
  end
end
