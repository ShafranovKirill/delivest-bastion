defmodule Bastion.Nodes.Heartbeat do
  import Ecto.Query
  alias Bastion.Nodes.{MetricSample, Node, Operation, Placement}
  alias Bastion.Repo

  def record_heartbeat(node_id, payload) when is_map(payload) do
    with %Node{} = node <- Repo.get(Node, node_id),
         sampled_raw when is_binary(sampled_raw) <- payload["sampled_at"],
         {:ok, parsed_at, _} <- DateTime.from_iso8601(sampled_raw),
         sample_id when is_binary(sample_id) and byte_size(sample_id) in 1..128 <-
           payload["sample_id"],
         metrics when is_map(metrics) <- payload["metrics"],
         instances when is_list(instances) <- payload["instances"],
         version when is_binary(version) <- payload["version"],
         true <- Enum.all?(instances, &valid_instance_observation?/1) do
      now = DateTime.utc_now()
      sampled_at = %{parsed_at | microsecond: {elem(parsed_at.microsecond, 0), 6}}

      Repo.transaction(fn ->
        current = Repo.one!(from n in Node, where: n.id == ^node.id, lock: "FOR UPDATE")

        observation =
          if is_nil(current.sampled_at) or
               DateTime.compare(sampled_at, current.sampled_at) != :lt,
             do: [sampled_at: sampled_at, metrics: metrics],
             else: []

        infrastructure = payload["infrastructure"]

        infrastructure =
          if is_map(infrastructure) and is_boolean(infrastructure["ready"]),
            do: infrastructure,
            else: %{}

        current
        |> Ecto.Changeset.change(
          [
            last_seen_at: now,
            version: version,
            infrastructure: infrastructure,
            install_status:
              cond do
                infrastructure["ready"] == true and not is_nil(current.credential_hash) and
                    is_nil(current.registration_token_hash) ->
                  "ready"

                current.install_status == "ready" ->
                  "waiting_dependencies"

                true ->
                  current.install_status
              end
          ] ++ observation
        )
        |> Repo.update!()

        if infrastructure["ready"] == true and not is_nil(current.credential_hash) and
             is_nil(current.registration_token_hash) do
          case Repo.one(
                 from o in Operation,
                   where:
                     o.node_id == ^node.id and o.action == "provision_node" and
                       o.status == "waiting_external",
                   order_by: [desc: o.inserted_at],
                   limit: 1
               ) do
            nil ->
              :ok

            operation ->
              operation
              |> Ecto.Changeset.change(
                status: "ok",
                result: %{"ready" => true},
                progress: %{"stage" => "ready"},
                finished_at: now
              )
              |> Repo.update!()
          end
        end

        %MetricSample{
          node_id: node.id,
          sample_id: sample_id,
          sampled_at: sampled_at,
          received_at: now,
          metrics: Map.delete(metrics, "protection")
        }
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:node_id, :sample_id])

        Enum.each(instances, &record_instance_observation(node.id, &1, sampled_at))
      end)
      |> case do
        {:ok, _} ->
          Bastion.Nodes.Events.broadcast()
          :ok

        error ->
          error
      end
    else
      _ -> {:error, :invalid_heartbeat}
    end
  end

  def record_heartbeat(_, _), do: {:error, :invalid_heartbeat}

  defp record_instance_observation(
         node_id,
         %{"instance_id" => instance_id, "placement_revision" => revision, "status" => status} =
           data,
         sampled_at
       ) do
    placement =
      Repo.one(
        from p in Placement,
          where:
            p.node_id == ^node_id and p.instance_id == ^instance_id and p.revision == ^revision and
              p.state in ["active", "reserved"]
      )

    allowed =
      case placement do
        %Placement{state: "active"} ->
          true

        %Placement{state: "reserved", id: id} ->
          move =
            Repo.one(
              from o in Operation,
                where:
                  o.instance_id == ^instance_id and o.action == "instance_move" and
                    o.status == "waiting_external" and
                    fragment("?->>'target_placement_id' = ?", o.args, ^id),
                limit: 1
            )

          move && (status != "running" or data["transfer_ready"] == move.id)

        _ ->
          false
      end

    query =
      from p in Placement,
        where:
          p.id == ^(placement && placement.id) and
            (is_nil(p.observed_at) or p.observed_at <= ^sampled_at)

    observed = [observed_state: status, observed_at: sampled_at]

    observed =
      if is_binary(data["release_version"]),
        do: [{:observed_release, data["release_version"]} | observed],
        else: observed

    observed =
      if Map.has_key?(data, "restart_guard"),
        do: [{:restart_guard, data["restart_guard"]} | observed],
        else: observed

    if allowed, do: Repo.update_all(query, set: observed)

    if allowed and placement.state == "active" and is_map(data["mobile_registry"]),
      do: Bastion.MobileRegistry.observe(instance_id, placement.id, data["mobile_registry"])
  end

  defp record_instance_observation(_, _, _), do: :ok

  defp valid_instance_observation?(
         %{
           "instance_id" => id,
           "placement_revision" => revision,
           "status" => status
         } = data
       ) do
    match?({:ok, _}, Ecto.UUID.cast(id)) and is_integer(revision) and revision > 0 and
      status in ~w(running stopped degraded unknown) and
      (is_nil(data["release_version"]) or
         (is_binary(data["release_version"]) and
            Regex.match?(~r/\A\d+\.\d+\.\d+\z/, data["release_version"]))) and
      (not Map.has_key?(data, "restart_guard") or valid_restart_guard?(data["restart_guard"])) and
      (not Map.has_key?(data, "mobile_registry") or
         valid_mobile_registry_summary?(data["mobile_registry"])) and
      (is_nil(data["transfer_ready"]) or match?({:ok, _}, Ecto.UUID.cast(data["transfer_ready"])))
  end

  defp valid_instance_observation?(_), do: false

  defp valid_mobile_registry_summary?(%{"status" => "unavailable"}), do: true

  defp valid_mobile_registry_summary?(%{"status" => "ok", "registry_revision" => revision}),
    do: is_integer(revision) and revision >= 0

  defp valid_mobile_registry_summary?(_), do: false

  defp valid_restart_guard?(guard) when is_list(guard) and length(guard) <= 5 do
    Enum.all?(guard, fn item ->
      case item do
        %{"service" => "node", "state" => "unknown"} ->
          map_size(item) == 2

        %{"service" => service, "state" => "tripped", "restarts" => count} ->
          map_size(item) == 3 and service in ~w(gateway server client postgres s3) and
            is_integer(count) and count in 1..1000

        _ ->
          false
      end
    end) and length(Enum.uniq_by(guard, & &1["service"])) == length(guard)
  end

  defp valid_restart_guard?(_), do: false

  def prune_metrics(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -Bastion.Metrics.keep_days() * 86_400)
    {count, _} = Repo.delete_all(from sample in MetricSample, where: sample.sampled_at < ^cutoff)
    count
  end
end
