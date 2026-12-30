defmodule BastionWeb.AthenaProtocolTest do
  use BastionWeb.ChannelCase, async: false

  alias Bastion.{Nodes, Repo}
  alias Bastion.Nodes.Operation
  alias BastionWeb.NodeSocket

  @fixture Path.join(__DIR__, "../../fixtures/athena_protocol.json")
           |> Path.expand()
           |> File.read!()
           |> Jason.decode!()

  @old_bastion System.get_env("ATHENA_OLD_BASTION") == "1"

  for {node_name, node} <- @fixture["nodes"],
      {bastion_name, bastion} <- @fixture["bastions"],
      (@old_bastion and bastion_name == "before_ping") or
        (not @old_bastion and bastion_name == "40be123") do
    test "#{node_name} to #{bastion_name}: v1 negotiation and replay", _ctx do
      {:ok, node, token} = Nodes.create_node("athena-protocol")
      {:ok, _, credential} = Nodes.register(token, 1)
      instance_id = Ecto.UUID.generate()

      {:ok, _placement} =
        Nodes.prepare_instance(node.id, instance_id, "Cafe", %{}, "cafe", 18_080)

      topic = "node:" <> node.id
      node_caps = unquote(node["capabilities"])
      bastion_caps = unquote(bastion["capabilities"])
      expected = Enum.filter(node_caps, &(&1 in bastion_caps))
      assert Enum.all?(@fixture["required"], &(&1 in expected))
      assert "ping_v1" in expected == ("ping_v1" in node_caps and "ping_v1" in bastion_caps)

      {:ok, socket} =
        connect(NodeSocket, %{},
          connect_info: %{x_headers: [{"x-delivest-node-token", credential}]}
        )

      assert {:error, %{reason: "unsupported_protocol"}} =
               subscribe_and_join(socket, topic, %{
                 "protocol_version" => @fixture["unsupported_version"],
                 "capabilities" => node_caps
               })

      {:ok, no_cap_reply, no_cap_channel} =
        subscribe_and_join(socket, topic, %{"protocol_version" => 1, "capabilities" => []})

      assert no_cap_reply.capabilities == []
      ref = push(no_cap_channel, "mobile_registry_snapshot", %{})
      assert_reply ref, :error, %{reason: "unsupported_extension"}
      Process.unlink(no_cap_channel.channel_pid)
      assert :ok = close(no_cap_channel)

      {:ok, reply, joined} =
        subscribe_and_join(socket, topic, %{
          "protocol_version" => @fixture["protocol_version"],
          "capabilities" => node_caps
        })

      assert reply.capabilities == expected

      {:ok, operation} = Nodes.queue(instance_id, @fixture["command"]["action"], "operator")
      assert_push "command", payload

      expected_command =
        @fixture["command"]
        |> Map.merge(%{
          "operation_id" => operation.id,
          "node_id" => node.id,
          "instance_id" => instance_id
        })

      assert Map.new(payload, fn {key, value} -> {to_string(key), value} end) == expected_command
      ref = push(joined, "unknown_event", %{})
      assert_reply ref, :error, %{reason: "unknown_event"}

      # The first delivery is interrupted before the ACK reaches Bastion.
      Process.unlink(joined.channel_pid)
      assert :ok = close(joined)
      assert %Operation{status: "pending", acknowledged_at: nil} = Repo.reload!(operation)

      {:ok, _, before_ack} =
        subscribe_and_join(socket, topic, %{"protocol_version" => 1, "capabilities" => node_caps})

      assert_push "command", first_replay
      assert first_replay == payload
      ack = Map.put(@fixture["command_ack"], "operation_id", operation.id)
      ref = push(before_ack, "command_ack", ack)
      assert_reply ref, :ok
      assert %Operation{status: "running"} = Repo.reload!(operation)

      Process.unlink(before_ack.channel_pid)
      assert :ok = close(before_ack)

      {:ok, _, rejoined} =
        subscribe_and_join(socket, topic, %{"protocol_version" => 1, "capabilities" => node_caps})

      assert_push "command", replay
      assert replay.operation_id == operation.id
      assert replay == payload
      result = Map.put(@fixture["command_result"], "operation_id", operation.id)
      ref = push(rejoined, "command_result", result)
      assert_reply ref, :ok
      ref = push(rejoined, "command_result", result)
      assert_reply ref, :ok
      assert [%Operation{status: "ok"}] = Nodes.operations_for(instance_id)
    end
  end
end
