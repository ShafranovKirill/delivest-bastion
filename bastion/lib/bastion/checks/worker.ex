defmodule Bastion.Checks.Worker do
  use Oban.Worker, queue: :checks, max_attempts: 1

  alias Bastion.{Downtime, Health, Instances, Maintenance}
  alias Bastion.Checks.External

  @impl Oban.Worker
  def perform(_job) do
    Bastion.Checks.Minute.plan(DateTime.utc_now())
    :ok
  end

  def check(instance, now \\ DateTime.utc_now(:second)) do
    external = External.run(instance.hosts)
    instance = Instances.get_instance(instance.id) || instance

    record(instance, external, now)
  end

  def record(instance, external, now) do
    if Maintenance.active?(instance, now) do
      {:ok, updated} = Instances.update_checks(instance, external, :maintenance)
      updated
    else
      check_unplanned(instance, external, now)
    end
  end

  defp check_unplanned(instance, external, now) do
    health =
      Health.evaluate(
        %{instance | external: external, checked_at: now, maintenance_until: nil},
        now
      )

    # Public availability is measurable even without an Agent heartbeat.
    health =
      if health.level in [:unknown, :offline] && is_nil(instance.stopped_at) &&
           instance.desired_state != "stopped" do
        failures =
          for {service, %{"ok" => false}} <- external, do: "Нет внешнего ответа: #{service}"

        if failures == [], do: health, else: %{level: :down, problems: failures}
      else
        health
      end

    down_since = if health.level == :down, do: instance.down_since || now
    {:ok, updated} = Instances.update_checks(instance, external, health.level, down_since)

    site_health =
      if instance.transport == "node" and health.level == :offline,
        do: %{health | level: :unknown},
        else: health

    Downtime.track(updated, site_health, now)
    updated
  end
end
