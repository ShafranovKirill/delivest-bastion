defmodule BastionWeb.Measurement do
  use BastionWeb, :html
  import Ecto.Query
  alias Bastion.{Repo, Monitoring, Checks.Minute, Fleet, Nodes, Nodes.Node, Nodes.Placement}
  alias Bastion.Monitoring.Incident

  def summary(assigns) do
    cycle =
      Repo.one(
        from c in "check_cycles",
          where: c.state == "planned",
          order_by: [desc: c.minute],
          limit: 1,
          select: {type(c.minute, :utc_datetime), c.expected}
      )

    {at, expected} = cycle || {nil, 0}

    done =
      if at,
        do:
          Repo.aggregate(
            from(m in Minute, where: m.minute == ^at and m.state in ["complete", "superseded"]),
            :count
          ),
        else: 0

    last_complete =
      Repo.one(
        from c in "check_cycles",
          as: :cycle,
          where:
            c.state == "planned" and
              type(c.minute, :utc_datetime) >= ^DateTime.add(assigns.now, -180) and
              c.expected ==
                subquery(
                  from m in Minute,
                    where:
                      m.minute == parent_as(:cycle).minute and
                        m.state in ["complete", "superseded"],
                    select: count()
                ),
          select: type(max(c.minute), :utc_datetime)
      )

    open = Repo.aggregate(from(i in Incident, where: is_nil(i.ended_at)), :count)
    leads = Repo.aggregate(from(l in Bastion.Landing.Lead, where: l.status == "new"), :count)

    assigns =
      assign(assigns,
        last_complete: last_complete,
        at: at,
        expected: expected,
        done: done,
        open: open,
        leads: leads
      )

    ~H"""
    <section class="bs-infra-card bs-infra-section space-y-2" id="monitor-summary">
      <h2>Минутные проверки</h2>
      <p :if={stale?(@at, @now)} role="alert" class="text-warning">Нет свежего цикла планировщика</p>
      <.link class="bs-link block" navigate="/monitoring/checks">{Fleet.time(@at)} · завершено {@done} из {@expected}</.link>
      <p class={(!@last_complete || DateTime.diff(@now, @last_complete) > 150) && "text-warning"}>
        Последний полный цикл за три минуты · {Fleet.time(@last_complete)}
      </p>
      <.link class="bs-link block" navigate="/monitoring/incidents?state=open">Открытые инциденты · {@open}</.link>
      <.link class="bs-link block" navigate="/landing?tab=leads">Новые заявки · {@leads}</.link>
    </section>
    """
  end

  def stale?(at, now), do: is_nil(at) or DateTime.diff(now, at) not in -30..90

  defp current(%Node{} = n) do
    q =
      from m in Minute,
        where: m.kind == "node" and m.target_id == ^n.id and m.revision == ^n.credential_revision

    case latest(q) do
      %{state: "complete", facts: f} = m when is_map(f) ->
        if f["session"] == n.probe_session, do: m

      m ->
        m
    end
  end

  defp current(i) do
    q = from m in Minute, where: m.kind == "instance" and m.target_id == ^i.id

    case Nodes.placement_for(i.id) do
      nil -> latest(from m in q, where: is_nil(m.node_id) and m.revision == 0)
      p -> latest(from m in q, where: m.node_id == ^p.node_id and m.revision == ^p.revision)
    end
  end

  defp latest(q),
    do:
      Repo.one(
        from m in q,
          where: m.state not in ["superseded", "pending", "running"],
          order_by: [desc: m.minute],
          limit: 1
      )

  defp affected(%Node{} = n, now) do
    Repo.all(
      from m in Minute,
        join: p in Placement,
        on:
          p.instance_id == m.target_id and p.node_id == m.node_id and p.revision == m.revision and
            p.state == "active",
        join: i in assoc(p, :instance),
        where:
          m.kind == "instance" and m.node_id == ^n.id and m.minute >= ^DateTime.add(now, -150) and
            m.state not in ["pending", "running", "superseded"],
        distinct: m.target_id,
        order_by: [desc: m.minute],
        select: {i.name, m}
    )
    |> Enum.filter(fn {_, m} ->
      m.state == "complete" && !stale?(m.finished_at, now) && !m.facts["stopped"] &&
        m.facts["external"] && Monitoring.site(m)["failure"]
    end)
  end

  defp affected(_, _), do: []

  def describe(nil), do: "Нет данных текущей ревизии"

  def describe(%{state: "complete", kind: "node", facts: f}) do
    link =
      %{
        "pong" => "Нода отвечает",
        "registration" => "Ожидает регистрации",
        "revoked" => "Доступ отозван",
        "heartbeat_only" => "Только heartbeat",
        "disconnected" => "Нет канала",
        "timeout" => "Нет ответа за 10 с"
      }[f["link"]]

    heart =
      %{
        "stale" => "Нет свежих метрик",
        "starting" => "Первое подключение",
        "fresh" => "Метрики актуальны"
      }[f["heartbeat"]]

    Enum.join([link, heart], " · ")
  end

  def describe(%{state: "complete", facts: %{"stopped" => true}}), do: "Плановая остановка"
  def describe(%{state: "complete"} = m), do: Monitoring.site(m)["state"]

  def describe(m),
    do:
      %{
        "missed" => "Проверка пропущена",
        "worker_error" => "Ошибка проверки",
        "pending" => "В очереди",
        "running" => "Выполняется",
        "superseded" => "Ревизия заменена"
      }[m.state] || m.state

  defp management(%Node{}), do: nil

  defp management(%{transport: "node"} = i) do
    case Nodes.placement_for(i.id) do
      nil ->
        "Нет размещения"

      p ->
        m = current(p.node)

        if m && !stale?(m.finished_at, DateTime.utc_now()),
          do: describe(m),
          else: "Нет свежего замера"
    end
  end

  defp management(i), do: if(i.online, do: "Agent на связи", else: "Agent не на связи")

  def card(assigns) do
    assigns =
      assign(assigns,
        m: current(assigns.target),
        control: management(assigns.target),
        affected: affected(assigns.target, assigns.now),
        silence: Monitoring.silence(assigns.target, assigns.now)
      )

    ~H"""
    <section class="bs-infra-card bs-infra-section space-y-2" id="measurement">
      <h2>Последняя проверка</h2>
      <p :if={@silence}>{@silence}</p>
      <p :if={stale?(@m && @m.finished_at, @now)} class="text-warning" role="status">
        Нет свежих данных
      </p>
      <p :if={@m}>
        {Fleet.time(@m.finished_at)} · {if @m.duration_ms,
          do: "#{@m.duration_ms} мс",
          else: "Длительность неизвестна"}
      </p>
      <p>{describe(@m)}</p>
      <p :if={@control}>Управление · {@control}</p>
      <.link
        :for={{name, m} <- @affected}
        class="bs-link block"
        navigate={~p"/instances/#{m.target_id}/state"}
      >Затронута франшиза {name} · {describe(m)}</.link>
      <.link class="bs-link" navigate={~p"/monitoring/checks?#{%{target: @target.id}}"}>История проверок</.link>
    </section>
    """
  end
end
