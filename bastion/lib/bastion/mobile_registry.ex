defmodule Bastion.MobileRegistry do
  import Ecto.Query

  alias Bastion.Nodes.{MobileRegistrySnapshot, Placement}
  alias Bastion.Repo

  @max_bytes 64_000
  @max_apps 20
  @fields ~w(app_id application_id brand environment api_domain links_domain certificate_fingerprints push_project_id rustore_url published_version api_contract_version)

  def get(instance_id), do: Repo.get(MobileRegistrySnapshot, instance_id)

  def generations_for_node(node_id) do
    Repo.all(from p in Placement, where: p.node_id == ^node_id and p.state == "active")
    |> Enum.reduce(%{}, fn placement, result ->
      case get(placement.instance_id) do
        %MobileRegistrySnapshot{placement_id: id} = row when id == placement.id ->
          Map.put(
            result,
            placement.instance_id,
            row.pending_generation || row.generation || placement.id
          )

        _ ->
          result
      end
    end)
  end

  def request_reconcile(%Placement{} = placement) do
    Repo.transaction(fn ->
      current =
        Repo.one(
          from p in Placement,
            where: p.id == ^placement.id and p.state == "active",
            lock: "FOR UPDATE"
        )

      if is_nil(current), do: Repo.rollback(:stale_placement)
      token = Ecto.UUID.generate()

      row =
        Repo.get(MobileRegistrySnapshot, placement.instance_id) ||
          %MobileRegistrySnapshot{instance_id: placement.instance_id}

      row
      |> Ecto.Changeset.change(
        placement_id: placement.id,
        pending_generation: token,
        sync_status: "needs_reconcile"
      )
      |> Repo.insert_or_update!()

      token
    end)
  end

  def status(nil, _placement), do: "unsupported"

  def status(snapshot, nil),
    do: if(snapshot.sync_status == "conflict", do: "conflict", else: "stale")

  def status(snapshot, placement) do
    cond do
      snapshot.sync_status == "conflict" ->
        "conflict"

      snapshot.placement_id != placement.id ->
        "stale"

      snapshot.sync_status == "source_unavailable" and is_nil(snapshot.received_at) ->
        "source_unavailable"

      is_nil(placement.observed_at) or
          DateTime.diff(DateTime.utc_now(), placement.observed_at) > 90 ->
        "stale"

      is_nil(snapshot.received_at) ->
        "unsupported"

      snapshot.sync_status == "source_unavailable" ->
        "source_unavailable"

      snapshot.sync_status == "needs_reconcile" ->
        "stale"

      true ->
        "current"
    end
  end

  def observe(instance_id, placement_id, %{"status" => status} = summary)
      when status in ["ok", "unavailable"] do
    current = Repo.get(MobileRegistrySnapshot, instance_id)

    cond do
      status == "unavailable" ->
        if is_nil(current) or current.sync_status not in ["conflict", "needs_reconcile"] do
          (current ||
             %MobileRegistrySnapshot{instance_id: instance_id, placement_id: placement_id})
          |> Ecto.Changeset.change(sync_status: "source_unavailable")
          |> Repo.insert_or_update!()
        end

      current && current.placement_id == placement_id &&
        current.registry_revision == summary["registry_revision"] &&
          current.sync_status == "source_unavailable" ->
        current |> Ecto.Changeset.change(sync_status: "current") |> Repo.update!()

      true ->
        :ok
    end
  end

  def observe(_, _, _), do: :ok

  def receive_snapshot(node_id, payload) when is_map(payload) do
    with :ok <- validate(payload),
         {:ok, observed_at, _} <- DateTime.from_iso8601(payload["observed_at"]) do
      observed_at = %{observed_at | microsecond: {elem(observed_at.microsecond, 0), 6}}

      Repo.transaction(fn ->
        # Serialize package ownership and first inserts as well as updates.
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [42_917])
        id = payload["instance_id"]

        placement =
          Repo.one(
            from p in Placement,
              where: p.instance_id == ^id and p.state == "active",
              lock: "FOR UPDATE"
          )

        if is_nil(placement) or placement.node_id != node_id or
             placement.revision != payload["placement_revision"],
           do: Repo.rollback(:stale_placement)

        existing =
          Repo.one(
            from s in MobileRegistrySnapshot, where: s.instance_id == ^id, lock: "FOR UPDATE"
          )

        apps = Enum.map(payload["applications"], &Map.take(&1, @fields))

        digest =
          :crypto.hash(:sha256, Jason.encode!(Enum.sort_by(apps, & &1["app_id"])))
          |> Base.encode16(case: :lower)

        revision = payload["registry_revision"]

        current_generation =
          if existing && existing.placement_id == placement.id,
            do: existing.generation || placement.id,
            else: placement.id

        pending_generation =
          if existing && existing.placement_id == placement.id,
            do: existing.pending_generation,
            else: nil

        incoming_generation = payload["registry_generation"] || placement.id
        reconciling? = not is_nil(pending_generation) && incoming_generation == pending_generation

        cond do
          (not is_nil(pending_generation) and not reconciling?) or
              (not reconciling? and incoming_generation != current_generation) ->
            {:error, :stale_generation}

          package_conflict?(id, apps) ->
            mark_conflict(existing, id, placement.id)
            {:ok, :package_conflict}

          not reconciling? && existing && is_integer(existing.registry_revision) &&
            existing.placement_id == placement.id &&
              revision < existing.registry_revision ->
            {:ok, :stale}

          not reconciling? && existing && existing.placement_id == placement.id &&
            revision == existing.registry_revision && digest != existing.digest ->
            mark_conflict(existing, id, placement.id)
            {:ok, :revision_conflict}

          not reconciling? && existing && existing.placement_id == placement.id &&
              revision == existing.registry_revision ->
            {:ok, :duplicate}

          true ->
            now = DateTime.utc_now()

            changes = %{
              placement_id: placement.id,
              generation: incoming_generation,
              pending_generation: nil,
              registry_revision: revision,
              digest: digest,
              applications: apps,
              observed_at: observed_at,
              received_at: now,
              sync_status: "current"
            }

            (existing || %MobileRegistrySnapshot{instance_id: id})
            |> Ecto.Changeset.change(changes)
            |> Repo.insert_or_update!()

            {:ok, :accepted}
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, reason} -> {:error, reason}
      end
    else
      :error -> {:error, :invalid_snapshot}
      _ -> {:error, :invalid_snapshot}
    end
  end

  def receive_snapshot(_, _), do: {:error, :invalid_snapshot}

  defp mark_conflict(existing, id, placement_id) do
    (existing || %MobileRegistrySnapshot{instance_id: id})
    |> Ecto.Changeset.change(sync_status: "conflict", placement_id: placement_id)
    |> Repo.insert_or_update!()
  end

  defp package_conflict?(id, apps) do
    packages = MapSet.new(Enum.map(apps, & &1["application_id"]))

    Repo.all(from s in MobileRegistrySnapshot, where: s.instance_id != ^id)
    |> Enum.any?(fn row ->
      Enum.any?(row.applications, &MapSet.member?(packages, &1["application_id"]))
    end)
  end

  defp validate(payload) do
    apps = payload["applications"]

    with {:ok, _} <- Ecto.UUID.cast(payload["instance_id"]),
         revision when is_integer(revision) and revision > 0 <- payload["placement_revision"],
         revision when is_integer(revision) and revision >= 0 <- payload["registry_revision"],
         true <-
           is_nil(payload["registry_generation"]) or
             match?({:ok, _}, Ecto.UUID.cast(payload["registry_generation"])),
         1 <- payload["format_version"],
         observed when is_binary(observed) <- payload["observed_at"],
         true <- byte_size(observed) <= 64,
         true <- is_list(apps) and length(apps) <= @max_apps,
         true <- Enum.all?(apps, &valid_app?/1),
         true <- byte_size(Jason.encode!(payload)) <= @max_bytes do
      :ok
    else
      _ -> {:error, :invalid_snapshot}
    end
  end

  defp valid_app?(app) when is_map(app) do
    Enum.all?(~w(app_id application_id brand environment api_domain links_domain), fn key ->
      is_binary(app[key]) and byte_size(app[key]) in 1..255
    end) and app["environment"] in ~w(production test staging) and
      app["api_contract_version"] == 1 and
      is_list(app["certificate_fingerprints"]) and
      Enum.all?(app["certificate_fingerprints"], &(is_binary(&1) and byte_size(&1) <= 255)) and
      Enum.all?(~w(push_project_id rustore_url published_version), fn key ->
        is_nil(app[key]) or (is_binary(app[key]) and byte_size(app[key]) <= 2048)
      end) and
      (is_nil(app["rustore_url"]) or
         String.starts_with?(app["rustore_url"], "https://"))
  end

  defp valid_app?(_), do: false
end
