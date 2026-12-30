defmodule BastionWeb.NodeChannel do
  use Phoenix.Channel

  alias Bastion.Nodes
  alias Bastion.MobileRegistry

  @impl true
  def join("node:" <> node_id, %{"protocol_version" => 1} = params, socket) do
    if node_id == socket.assigns.node_id and authorized?(socket) do
      send(self(), :after_join)

      caps =
        Enum.filter(
          ~w(mobile_registry_v1 ping_v1 protection_http_apply_v1 protection_http_revoke_v1),
          &(&1 in List.wrap(params["capabilities"]))
        )

      mobile? = "mobile_registry_v1" in caps
      Bastion.Checks.Ping.attach(node_id, socket.assigns.credential_revision, "ping_v1" in caps)

      {:ok,
       %{
         capabilities: caps,
         mobile_registry_generations:
           if(mobile?, do: MobileRegistry.generations_for_node(node_id), else: %{})
       },
       socket
       |> Phoenix.Socket.assign(:mobile_registry?, mobile?)
       |> Phoenix.Socket.assign(:capabilities, caps)}
    else
      {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _, _), do: {:error, %{reason: "unsupported_protocol"}}

  @impl true
  def handle_info({:probe, caller, id}, socket) do
    if authorized?(socket) do
      push(socket, "ping", %{request_id: id})
      {:noreply, Phoenix.Socket.assign(socket, :probe, {caller, id})}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:after_join, socket) do
    if authorized?(socket) do
      Nodes.subscribe_commands(socket.assigns.node_id)

      for operation <- Nodes.pending_operations(socket.assigns.node_id) do
        if supported?(socket, operation),
          do: push(socket, "command", Nodes.command_payload(operation))
      end
    end

    {:noreply, socket}
  end

  def handle_info({:push_operation, operation}, socket) do
    if authorized?(socket) and Nodes.deliverable?(operation) and supported?(socket, operation),
      do: push(socket, "command", Nodes.command_payload(operation))

    {:noreply, socket}
  end

  def handle_info({:mobile_registry_reconcile, instance_id, generation}, socket) do
    if authorized?(socket) and socket.assigns[:mobile_registry?],
      do:
        push(socket, "mobile_registry_reconcile", %{
          instance_id: instance_id,
          registry_generation: generation
        })

    {:noreply, socket}
  end

  @impl true
  def handle_in("pong", %{"request_id" => id}, socket) do
    with {caller, ^id} <- socket.assigns[:probe], :ok <- authorize(socket) do
      send(caller, {:pong, self(), id})
      {:noreply, Phoenix.Socket.assign(socket, :probe, nil)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_in("heartbeat", payload, socket) do
    with :ok <- authorize(socket),
         :ok <- Nodes.record_heartbeat(socket.assigns.node_id, payload) do
      {:reply, :ok, socket}
    else
      _ -> {:reply, {:error, %{reason: "invalid_heartbeat"}}, socket}
    end
  end

  def handle_in("mobile_registry_snapshot", payload, socket) do
    with :ok <- authorize(socket),
         true <- socket.assigns[:mobile_registry?],
         {:ok, status} <- MobileRegistry.receive_snapshot(socket.assigns.node_id, payload) do
      push(socket, "mobile_registry_ack", %{
        instance_id: payload["instance_id"],
        placement_revision: payload["placement_revision"],
        registry_revision: payload["registry_revision"],
        registry_generation: payload["registry_generation"],
        status: status
      })

      {:reply, :ok, socket}
    else
      {:error, reason} when reason in [:stale_placement, :stale_generation] ->
        push(socket, "mobile_registry_ack", %{
          instance_id: payload["instance_id"],
          placement_revision: payload["placement_revision"],
          registry_revision: payload["registry_revision"],
          registry_generation: payload["registry_generation"],
          status: to_string(reason)
        })

        {:reply, :ok, socket}

      {:error, reason} ->
        {:reply, {:error, %{reason: to_string(reason)}}, socket}

      _ ->
        {:reply, {:error, %{reason: "unsupported_extension"}}, socket}
    end
  end

  def handle_in("bootstrap_credentials", payload, socket) do
    with :ok <- authorize(socket),
         :ok <- Nodes.store_bootstrap_credentials(socket.assigns.node_id, payload) do
      push(socket, "bootstrap_credentials_ack", %{
        instance_id: payload["instance_id"],
        placement_revision: payload["placement_revision"]
      })

      {:reply, :ok, socket}
    else
      _ -> {:reply, {:error, %{reason: "invalid_bootstrap_credentials"}}, socket}
    end
  end

  def handle_in(event, %{"operation_id" => operation_id} = payload, socket)
      when event in ~w(command_ack command_progress command_result) do
    with :ok <- authorize(socket),
         {:ok, _operation} <-
           Nodes.update_operation(socket.assigns.node_id, operation_id, event, payload) do
      {:reply, :ok, socket}
    else
      {:error, reason} -> {:reply, {:error, %{reason: to_string(reason)}}, socket}
    end
  end

  def handle_in(_, _, socket), do: {:reply, {:error, %{reason: "unknown_event"}}, socket}

  defp supported?(socket, %{action: action, requested_by: requested_by})
       when action in ~w(protection_http_apply_v1 protection_http_revoke_v1),
       do:
         action in (socket.assigns[:capabilities] || []) and
           BastionWeb.Auth.current_admin?(requested_by)

  defp supported?(_, _), do: true

  defp authorized?(socket), do: authorize(socket) == :ok

  defp authorize(socket) do
    if Nodes.credential_active?(socket.assigns.node_id, socket.assigns.credential_revision),
      do: :ok,
      else: {:error, :unauthorized}
  end
end
