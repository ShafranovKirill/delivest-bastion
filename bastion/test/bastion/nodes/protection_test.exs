defmodule Bastion.Nodes.ProtectionTest do
  use Bastion.DataCase, async: false

  alias Bastion.Nodes
  alias Bastion.Nodes.Protection

  test "HTTP ban accepts only a bounded target, route and expiry" do
    args = %{
      "ban_id" => Ecto.UUID.generate(),
      "placement_id" => Ecto.UUID.generate(),
      "scope" => "route",
      "target" => "example.com",
      "route" => "staff_login",
      "client_ip" => "203.0.113.4",
      "reason" => "manual",
      "source" => "bastion",
      "expires_at" => DateTime.utc_now() |> DateTime.add(900) |> DateTime.to_iso8601()
    }

    assert Protection.valid_apply_args?(args)
    refute Protection.valid_apply_args?(%{args | "route" => "/admin"})
    refute Protection.valid_apply_args?(%{args | "target" => "other.com:443"})
    refute Protection.valid_apply_args?(%{args | "source" => "unknown"})

    refute Protection.valid_apply_args?(%{
             args
             | "expires_at" => DateTime.utc_now() |> DateTime.add(7200) |> DateTime.to_iso8601()
           })

    refute Protection.valid_apply_args?(Map.put(args, "shell", "true"))
    assert Protection.valid_revoke_args?(Map.take(args, ~w(ban_id placement_id)))
    refute Protection.valid_revoke_args?(Map.take(args, ~w(ban_id)))
  end

  test "a ban command cannot target another placement or bypass observe mode" do
    {:ok, node, _} = Nodes.create_node("protection-test")
    first = Ecto.UUID.generate()
    second = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, first, "First", %{}, "first", 18_080)
    {:ok, _} = Nodes.prepare_instance(node.id, second, "Second", %{}, "second", 18_081)

    args = %{
      "ban_id" => Ecto.UUID.generate(),
      "placement_id" => second,
      "scope" => "domain",
      "target" => "example.com",
      "route" => "",
      "client_ip" => "203.0.113.4",
      "reason" => "manual",
      "source" => "bastion",
      "expires_at" => DateTime.utc_now() |> DateTime.add(900) |> DateTime.to_iso8601()
    }

    assert {:error, :placement_mismatch} =
             Nodes.queue(first, "protection_http_apply_v1", "admin", args)

    assert {:error, :invalid_action_or_args} =
             Nodes.queue(second, "protection_http_apply_v1", "not-admin", args)

    assert {:error, :protection_not_ready} =
             Nodes.queue(second, "protection_http_apply_v1", "admin", args)

    assert Nodes.pending_operations(node.id) == []
  end

  test "apply, repeated result, revoke and expiry stay within one placement" do
    {:ok, node, _} = Nodes.create_node("protection-lifecycle")
    id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Protected", %{}, "protected", 18_080)
    domain = Bastion.Repo.insert!(%Bastion.Domains.Domain{hostname: "example.com"})

    Bastion.Repo.insert!(%Bastion.Domains.Binding{
      domain_id: domain.id,
      instance_id: id,
      purpose: "site",
      state: "connected"
    })

    now = DateTime.utc_now()
    ban_id = Ecto.UUID.generate()
    metrics = %{"protection" => %{"http" => %{"state" => "enforce"}, "bans" => []}}

    heartbeat = %{
      "sample_id" => "p-1",
      "sampled_at" => DateTime.to_iso8601(now),
      "version" => "0.5.0",
      "metrics" => metrics,
      "instances" => []
    }

    assert :ok = Nodes.record_heartbeat(node.id, heartbeat)

    args = %{
      "ban_id" => ban_id,
      "placement_id" => id,
      "scope" => "route",
      "target" => "example.com",
      "route" => "staff_login",
      "client_ip" => "203.0.113.4",
      "reason" => "manual",
      "source" => "bastion",
      "expires_at" => now |> DateTime.add(900) |> DateTime.to_iso8601()
    }

    assert {:ok, operation} = Nodes.queue(id, "protection_http_apply_v1", "admin", args)
    assert operation.requested_by == "admin"

    assert {:ok, _} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{}
             })

    assert {:ok, _} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{}
             })

    assert length(Nodes.operations_for(id)) == 1

    ban = %{
      "id" => ban_id,
      "placement_id" => id,
      "state" => "active",
      "scope" => "route",
      "target" => "example.com",
      "route" => "staff_login",
      "reason" => "manual",
      "expires_at" => args["expires_at"]
    }

    assert :ok =
             Nodes.record_heartbeat(node.id, %{
               heartbeat
               | "sample_id" => "p-2",
                 "metrics" => put_in(metrics, ["protection", "bans"], [ban])
             })

    assert {:ok, revoke} =
             Nodes.queue(id, "protection_http_revoke_v1", "admin", %{
               "ban_id" => ban_id,
               "placement_id" => id
             })

    assert revoke.requested_by == "admin"

    assert {:ok, _} =
             Nodes.update_operation(node.id, revoke.id, "command_result", %{
               "status" => "ok",
               "result" => %{}
             })

    assert :ok = Nodes.record_heartbeat(node.id, %{heartbeat | "sample_id" => "p-3"})

    assert {:error, :ban_not_active} =
             Nodes.queue(id, "protection_http_revoke_v1", "admin", %{
               "ban_id" => ban_id,
               "placement_id" => id
             })

    [sample | _] = Bastion.Repo.all(Bastion.Nodes.MetricSample)
    refute Map.has_key?(sample.metrics, "protection")
  end
end
