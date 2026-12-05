defmodule BastionWeb.NodeChannelTest do
  use BastionWeb.ChannelCase, async: false

  alias Bastion.Nodes
  alias Bastion.Nodes.Operation
  alias Bastion.Repo
  alias BastionWeb.NodeSocket

  test "mobile extension is negotiated and acknowledges only active placement snapshots" do
    {:ok, node, token} = Nodes.create_node("mobile")
    {:ok, _, credential} = Nodes.register(token, 1)
    id = Ecto.UUID.generate()
    {:ok, placement} = Nodes.prepare_instance(node.id, id, "Mobile", %{}, "mobile", 18_080)
    placement |> Ecto.Changeset.change(state: "active") |> Repo.update!()

    {:ok, socket} =
      connect(NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
      )

    {:ok, %{capabilities: []}, old} =
      subscribe_and_join(socket, "node:" <> node.id, %{"protocol_version" => 1})

    ref = push(old, "mobile_registry_snapshot", %{})
    assert_reply ref, :error, %{reason: "unsupported_extension"}

    {:ok, socket} =
      connect(NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
      )

    {:ok, %{capabilities: ["mobile_registry_v1"]}, joined} =
      subscribe_and_join(socket, "node:" <> node.id, %{
        "protocol_version" => 1,
        "capabilities" => ["mobile_registry_v1"]
      })

    payload = %{
      "instance_id" => id,
      "placement_revision" => 1,
      "registry_revision" => 1,
      "format_version" => 1,
      "observed_at" => "2026-12-01T10:00:00Z",
      "applications" => []
    }

    ref = push(joined, "mobile_registry_snapshot", payload)
    assert_reply ref, :ok
    assert_push "mobile_registry_ack", %{instance_id: ^id, status: :accepted}
    ref = push(joined, "mobile_registry_snapshot", payload)
    assert_reply ref, :ok
    assert_push "mobile_registry_ack", %{instance_id: ^id, status: :duplicate}
  end

  test "node can join only its own topic and command results are scoped" do
    first_id = Ecto.UUID.generate()
    second_id = Ecto.UUID.generate()
    {:ok, node, token} = Nodes.create_node("pilot")
    {:ok, _, credential} = Nodes.register(token, 1)
    {:ok, _} = Nodes.prepare_instance(node.id, first_id, "First", %{}, "pilot-a", 18080)
    {:ok, _} = Nodes.prepare_instance(node.id, second_id, "Second", %{}, "pilot-b", 18081)

    assert :error =
             connect(NodeSocket, %{},
               connect_info: %{x_headers: [{"x-delivest-node-token", "wrong"}]}
             )

    {:ok, socket} =
      connect(NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
      )

    assert {:error, %{reason: "unauthorized"}} =
             subscribe_and_join(socket, "node:" <> Ecto.UUID.generate(), %{
               "protocol_version" => 1
             })

    {:ok, _, socket} = subscribe_and_join(socket, "node:" <> node.id, %{"protocol_version" => 1})

    {:ok, operation} = Nodes.queue(first_id, "stop", "admin")
    assert_push "command", %{operation_id: id, instance_id: target_id, action: "stop"}
    assert id == operation.id
    assert target_id == first_id

    ref =
      push(socket, "command_result", %{"operation_id" => Ecto.UUID.generate(), "status" => "ok"})

    assert_reply ref, :error, %{reason: "operation_not_found"}

    ref = push(socket, "command_ack", %{"operation_id" => operation.id})
    assert_reply ref, :ok

    ref =
      push(socket, "command_result", %{
        "operation_id" => operation.id,
        "status" => "ok",
        "result" => %{}
      })

    assert_reply ref, :ok
    assert Nodes.operations_for(first_id) |> hd() |> Map.get(:status) == "ok"
    assert Nodes.operations_for(second_id) == []

    {:ok, _} = Nodes.revoke(Nodes.get_node(node.id))
    ref = push(socket, "heartbeat", %{})
    assert_reply ref, :error
  end

  test "v1 reconnect replays the original command and persists its result once" do
    {:ok, node, token} = Nodes.create_node("reconnect")
    {:ok, _, credential} = Nodes.register(token, 1)
    instance_id = Ecto.UUID.generate()
    {:ok, placement} = Nodes.prepare_instance(node.id, instance_id, "Cafe", %{}, "cafe", 18_080)
    topic = "node:" <> node.id

    {:ok, socket} =
      connect(NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
      )

    assert {:error, %{reason: "unsupported_protocol"}} =
             subscribe_and_join(socket, topic, %{"protocol_version" => 2})

    {:ok, %{capabilities: [], mobile_registry_generations: %{}}, joined} =
      subscribe_and_join(socket, topic, %{"protocol_version" => 1})

    {:ok, operation} = Nodes.queue(instance_id, "status", "operator")

    command = %{
      protocol_version: 1,
      operation_id: operation.id,
      node_id: node.id,
      instance_id: instance_id,
      placement_revision: placement.revision,
      action: "status",
      args: %{}
    }

    assert_push "command", ^command
    ref = push(joined, "command_ack", %{"operation_id" => operation.id})
    assert_reply ref, :ok
    assert %Operation{status: "running", acknowledged_at: %DateTime{}} = Repo.reload!(operation)

    progress = %{"stage" => "executing"}

    ref =
      push(joined, "command_progress", %{"operation_id" => operation.id, "progress" => progress})

    assert_reply ref, :ok
    assert %Operation{progress: ^progress} = Repo.reload!(operation)

    Process.unlink(joined.channel_pid)
    assert :ok = close(joined)

    {:ok, _, rejoined} = subscribe_and_join(socket, topic, %{"protocol_version" => 1})
    assert_push "command", ^command

    result = %{"status" => "running"}
    payload = %{"operation_id" => operation.id, "status" => "ok", "result" => result}
    ref = push(rejoined, "command_result", payload)
    assert_reply ref, :ok

    assert [
             %Operation{
               status: "ok",
               result: ^result,
               finished_at: %DateTime{},
               requested_by: "operator"
             } = finished
           ] = Nodes.operations_for(instance_id)

    ref = push(rejoined, "command_result", payload)
    assert_reply ref, :ok
    assert Nodes.operations_for(instance_id) == [finished]
  end

  test "bootstrap credentials are encrypted, acknowledged after commit and scoped to a placement" do
    {:ok, node, token} = Nodes.create_node("pilot")
    {:ok, _, credential} = Nodes.register(token, 1)
    id = Ecto.UUID.generate()
    {:ok, placement} = Nodes.prepare_instance(node.id, id, "Cafe", %{}, "delivest-cafe", 20_000)

    operation =
      %Operation{
        node_id: node.id,
        instance_id: id,
        placement_id: placement.id,
        placement_revision: placement.revision
      }
      |> Operation.changeset(%{action: "instance_create", status: "waiting_external", args: %{}})
      |> Repo.insert!()

    operation
    |> Ecto.Changeset.change(progress: %{"stage" => "waiting_dns"})
    |> Repo.update!()

    {:ok, socket} =
      connect(NodeSocket, %{},
        connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
      )

    {:ok, _, socket} = subscribe_and_join(socket, "node:" <> node.id, %{"protocol_version" => 1})

    payload = %{
      "instance_id" => id,
      "placement_revision" => 1,
      "admin_login" => "admin123",
      "admin_password" => "a-unique-secret-123456"
    }

    ref = push(socket, "bootstrap_credentials", payload)
    assert_reply ref, :error, %{reason: "invalid_bootstrap_credentials"}

    operation
    |> Ecto.Changeset.change(status: "running", progress: %{"stage" => "started"})
    |> Repo.update!()

    ref =
      push(socket, "command_result", %{
        "operation_id" => operation.id,
        "status" => "ok",
        "result" => %{"stage" => "ready"}
      })

    assert_reply ref, :ok
    assert Repo.get!(Operation, operation.id).status == "waiting_external"
    assert Repo.get!(Operation, operation.id).progress["stage"] == "verifying"

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        ref = push(socket, "bootstrap_credentials", payload)
        assert_reply ref, :ok
        assert_push "bootstrap_credentials_ack", %{instance_id: ^id, placement_revision: 1}
      end)

    refute log =~ payload["admin_password"]
    assert Repo.get!(Operation, operation.id).status == "waiting_external"

    instance = Repo.get!(Bastion.Instances.Instance, id)
    assert instance.admin_login == "admin123"
    refute instance.admin_password_encrypted == payload["admin_password"]

    assert {:ok, payload["admin_password"]} ==
             Bastion.Credentials.decrypt(instance.admin_password_encrypted)

    ref = push(socket, "bootstrap_credentials", payload)
    assert_reply ref, :ok
    assert_push "bootstrap_credentials_ack", %{instance_id: ^id, placement_revision: 1}

    ref =
      push(socket, "bootstrap_credentials", %{
        payload
        | "admin_password" => "different-secret-123456"
      })

    assert_reply ref, :error, %{reason: "invalid_bootstrap_credentials"}

    ref = push(socket, "bootstrap_credentials", %{payload | "placement_revision" => 2})
    assert_reply ref, :error, %{reason: "invalid_bootstrap_credentials"}

    {:ok, _} = Nodes.revoke(Nodes.get_node(node.id))
    ref = push(socket, "bootstrap_credentials", payload)
    assert_reply ref, :error, %{reason: "invalid_bootstrap_credentials"}
  end
end
