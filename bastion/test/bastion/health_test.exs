defmodule Bastion.HealthTest do
  use ExUnit.Case, async: true

  alias Bastion.Health
  alias Bastion.Instances.Instance

  @now ~U[2026-10-21 12:00:00Z]

  defp instance(attrs) do
    struct(
      %Instance{
        id: Ecto.UUID.generate(),
        name: "Pizza",
        online: true,
        last_seen_at: ~U[2026-10-21 11:59:50Z],
        status: Bastion.Fixtures.healthy_status(),
        external: %{"api" => %{"ok" => true, "status" => 200}}
      },
      attrs
    )
  end

  test "healthy instance is ok" do
    assert %{level: :ok, problems: []} = Health.evaluate(instance(%{}), @now)
  end

  test "managed instance uses current node connectivity and external checks" do
    managed =
      instance(%{
        transport: "node",
        last_seen_at: ~U[2026-10-21 11:50:00Z],
        checked_at: @now,
        external: %{"site" => %{"ok" => true}, "api" => %{"ok" => true}},
        status: %{
          "disk" => %{"used_kb" => 95, "total_kb" => 100},
          "env" => %{"missing" => ["OLD_VAR"]}
        }
      })

    assert %{level: :ok, problems: []} = Health.evaluate(managed, @now)

    assert %{level: :offline, problems: ["нет связи с нодой"]} =
             Health.evaluate(%{managed | online: false}, @now)

    expiring = put_in(managed.external["site"]["cert_expires_at"], "2026-10-25T00:00:00Z")

    assert %{level: :warning, problems: ["сертификат сайт истекает через 3 дн."]} =
             Health.evaluate(expiring, @now)
  end

  test "never seen instance has no data" do
    assert %{level: :unknown} = Health.evaluate(instance(%{last_seen_at: nil}), @now)
  end

  test "agent that went away is offline only after the grace period" do
    assert %{level: :ok} = Health.evaluate(instance(%{online: false}), @now)

    assert %{level: :offline} =
             Health.evaluate(
               instance(%{online: false, last_seen_at: ~U[2026-10-21 11:50:00Z]}),
               @now
             )
  end

  test "a planned stop is not an error" do
    status =
      put_in(Bastion.Fixtures.healthy_status(), ["containers"], [
        %{"service" => "server", "state" => "exited"}
      ])

    external = %{"api" => %{"ok" => false, "status" => 502}}

    assert %{level: :stopped, problems: []} =
             Health.evaluate(
               instance(%{status: status, external: external, stopped_at: @now}),
               @now
             )
  end

  test "maintenance takes precedence over stale agent and failed checks until expiry" do
    status = %{"error" => "unavailable"}
    until = DateTime.add(@now, 60)

    under_maintenance =
      instance(%{
        maintenance_until: until,
        online: false,
        last_seen_at: ~U[2026-10-21 11:50:00Z],
        status: status
      })

    assert %{level: :maintenance, problems: []} = Health.evaluate(under_maintenance, @now)
    assert %{level: :offline} = Health.evaluate(under_maintenance, until)
  end

  test "stopped containers and failed checks are errors" do
    status =
      Bastion.Fixtures.healthy_status()
      |> put_in(["containers"], [%{"service" => "server", "state" => "exited"}])
      |> put_in(["checks", "site"], %{"ok" => false, "status" => 502})

    external = %{"api" => %{"ok" => false, "error" => "timeout"}}

    assert %{level: :down, problems: problems} =
             Health.evaluate(instance(%{status: status, external: external}), @now)

    assert "контейнер server: exited" in problems
    assert "сайт не отвечает изнутри (HTTP 502)" in problems
    assert "API не отвечает снаружи (timeout)" in problems
  end

  test "full disk and expiring certificate are warnings" do
    status =
      put_in(Bastion.Fixtures.healthy_status(), ["disk"], %{"used_kb" => 95, "total_kb" => 100})

    external = %{
      "site" => %{"ok" => true, "status" => 200, "cert_expires_at" => "2026-10-25T00:00:00Z"}
    }

    assert %{
             level: :warning,
             problems: ["диск заполнен на 95%", "сертификат сайт истекает через 3 дн."]
           } =
             Health.evaluate(instance(%{status: status, external: external}), @now)
  end

  test "variables missing from .env are a warning" do
    status =
      Map.put(Bastion.Fixtures.healthy_status(), "env", %{"missing" => ["SMS_KEY", "NEW_FLAG"]})

    assert %{
             level: :warning,
             problems: ["в .env нет переменных из .env.example: SMS_KEY, NEW_FLAG"]
           } =
             Health.evaluate(instance(%{status: status}), @now)

    status = Map.put(Bastion.Fixtures.healthy_status(), "env", %{"missing" => []})
    assert %{level: :ok} = Health.evaluate(instance(%{status: status}), @now)
  end
end
