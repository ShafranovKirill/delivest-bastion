defmodule Bastion.ManagedSnapshotsTest do
  use Bastion.DataCase, async: false

  alias Bastion.{BackupStorage, ManagedSnapshots, Nodes, Repo}
  alias Bastion.ManagedSnapshots.RestoreDrillWorker
  alias Bastion.Snapshots.Snapshot

  setup do
    Application.put_env(:bastion, :offsite_storage,
      url: "https://offsite.test",
      bucket: "offsite",
      access_key: "key",
      secret_key: "secret"
    )

    System.put_env("MANAGED_BACKUP_ENCRYPTION_KEY", String.duplicate("x", 40))

    on_exit(fn ->
      Application.delete_env(:bastion, :offsite_storage)
      System.delete_env("MANAGED_BACKUP_ENCRYPTION_KEY")
    end)

    :ok
  end

  test "managed snapshot keeps upload credentials out of the operation and refreshes them for replay" do
    {:ok, node, token} = Nodes.create_node("pilot")
    {:ok, _, _} = Nodes.register(token, 1)

    :ok =
      Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.2.0",
        "metrics" => %{},
        "instances" => [],
        "infrastructure" => %{"ready" => true}
      })

    id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Pilot", %{}, "pilot", 18080)
    instance = Bastion.Instances.get_instance(id)

    assert {:ok, snapshot} = ManagedSnapshots.start(instance, "owner")
    operation = Repo.get!(Nodes.Operation, snapshot.node_operation_id)
    assert operation.args == %{"backup_id" => snapshot.id}
    assert {:error, :busy} = ManagedSnapshots.start(instance, "owner")

    payload = Nodes.command_payload(operation)
    assert payload.args["backup_id"] == snapshot.id
    assert String.starts_with?(payload.args["upload_url"], "http")

    assert {:ok, %Snapshot{id: sid}} =
             ManagedSnapshots.authorize_upload(snapshot.id, payload.args["token"])

    assert sid == snapshot.id
    refute inspect(operation) =~ payload.args["token"]

    snapshot
    |> Ecto.Changeset.change(status: "ok", checksum: String.duplicate("a", 64))
    |> Repo.update!()

    replay = Nodes.command_payload(operation)
    assert replay.args["token"] != ""
    assert {:ok, _} = ManagedSnapshots.authorize_upload(snapshot.id, replay.args["token"])
  end

  test "offsite storage is mandatory for managed copies" do
    Application.delete_env(:bastion, :offsite_storage)

    assert {:error, :offsite_storage_unavailable} =
             ManagedSnapshots.start(%Bastion.Instances.Instance{transport: "node"})
  end

  test "online PostgreSQL dump has its own operation and cannot be certified as a full copy" do
    {:ok, node, token} = Nodes.create_node("database-dump")
    {:ok, _, _} = Nodes.register(token, 1)
    instance_id = Ecto.UUID.generate()

    {:ok, placement} =
      Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)

    :ok =
      Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.2.0",
        "metrics" => %{},
        "instances" => [
          %{
            "instance_id" => instance_id,
            "placement_revision" => placement.revision,
            "status" => "running"
          }
        ],
        "infrastructure" => %{"ready" => true}
      })

    instance = Bastion.Instances.get_instance(instance_id)
    assert {:ok, snapshot} = ManagedSnapshots.start_database(instance, "owner")
    assert snapshot.kind == "postgres"
    assert String.ends_with?(snapshot.key, ".dump.enc")
    assert ManagedSnapshots.current(instance.id) == nil
    assert ManagedSnapshots.current(instance.id, "postgres").id == snapshot.id
    operation = Repo.get!(Nodes.Operation, snapshot.node_operation_id)
    assert operation.action == "backup_database"
    assert operation.args == %{"backup_id" => snapshot.id}
    assert Nodes.command_payload(operation).args["token"]

    timestamp = DateTime.utc_now()
    checksum = String.duplicate("a", 64)

    snapshot
    |> Ecto.Changeset.change(
      status: "uploaded",
      checksum: checksum,
      size: 100,
      integrity_checked_at: timestamp,
      finished_at: timestamp
    )
    |> Repo.update!()

    assert is_nil(ManagedSnapshots.latest(instance.id, "postgres"))
    assert String.ends_with?(Bastion.Snapshots.filename(snapshot), ".dump")

    assert {:ok, _} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{
                 "backup_id" => snapshot.id,
                 "sha256" => checksum,
                 "size" => 100,
                 "captured_at" => "2026-11-28T10:00:00Z",
                 "release_version" => "1.25.0"
               }
             })

    assert ManagedSnapshots.latest(instance.id, "postgres").release_compatibility == %{
             "captured_at" => "2026-11-28T10:00:00Z",
             "release_version" => "1.25.0"
           }

    assert {:error, :snapshot_not_ready} =
             ManagedSnapshots.confirm_restore(snapshot.id, "owner", "only database was restored")

    assert ManagedSnapshots.last_restore_checked(instance.id) == nil

    {:ok, next} = ManagedSnapshots.start_database(instance, "owner")

    next
    |> Ecto.Changeset.change(status: "uploaded", checksum: checksum, size: 100)
    |> Repo.update!()

    assert {:ok, _} =
             Nodes.update_operation(node.id, next.node_operation_id, "command_result", %{
               "status" => "ok",
               "result" => %{
                 "backup_id" => next.id,
                 "sha256" => String.duplicate("b", 64),
                 "size" => 100,
                 "captured_at" => "2026-11-28T11:00:00Z",
                 "release_version" => "1.25.0"
               }
             })

    assert ManagedSnapshots.current(instance.id, "postgres").status == "error"
    assert ManagedSnapshots.latest(instance.id, "postgres").id == snapshot.id
  end

  test "upload is idempotent for the same archive and rejects changed contents" do
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn
      %{request_path: "/backups"} = conn ->
        Plug.Conn.send_resp(conn, 200, "")

      %{method: "HEAD"} = conn ->
        Plug.Conn.send_resp(conn, 200, "")

      %{method: "DELETE"} = conn ->
        send(test_pid, {:deleted, conn.request_path})
        Plug.Conn.send_resp(conn, 204, "")

      conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn, length: 100_000)
        send(test_pid, {:stored, body})
        Plug.Conn.send_resp(conn, 200, "")
    end)

    id = Ecto.UUID.generate()
    node = ready_node()
    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)
    old = stored_full(instance_id, "predecessor", DateTime.add(DateTime.utc_now(), -86_400))
    {:ok, operation} = Nodes.queue_deferred(instance_id, "backup", "owner", %{"backup_id" => id})

    snapshot =
      Repo.insert!(%Snapshot{
        id: id,
        instance_id: instance_id,
        instance_name: "Pilot",
        key: "managed/test.enc",
        storage_profile_id: local_profile(),
        node_operation_id: operation.id
      })

    directory = Path.join(System.tmp_dir!(), "bastion-managed-test-#{id}")

    try do
      first = archive(directory, instance_id, "first")
      assert {:ok, saved} = ManagedSnapshots.store(snapshot, first)
      assert saved.status == "ok"
      assert is_binary(saved.checksum)
      assert_receive {:stored, ciphertext}
      refute ciphertext =~ "first"
      assert_receive {:deleted, "/backups/managed/predecessor.enc"}
      assert Repo.get!(Snapshot, old.id).status == "obsolete"

      assert {:ok, repeated} = ManagedSnapshots.store(saved, first)
      assert repeated.id == saved.id
      refute_receive {:stored, _}
      refute_receive {:deleted, _}

      changed = archive(directory, instance_id, "second")
      assert {:error, :backup_digest_conflict} = ManagedSnapshots.store(saved, changed)
      refute_receive {:stored, _}
    after
      File.rm_rf!(directory)
    end
  end

  test "a verified upload retires old full copies and retries failed deletion" do
    node = ready_node()
    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)
    old = stored_full(instance_id, "old-full", DateTime.add(DateTime.utc_now(), -86_400))

    dump =
      instance_id
      |> stored_full("old-dump", DateTime.add(DateTime.utc_now(), -90_000))
      |> Ecto.Changeset.change(kind: "postgres")
      |> Repo.update!()

    id = Ecto.UUID.generate()
    {:ok, operation} = Nodes.queue_deferred(instance_id, "backup", "owner", %{"backup_id" => id})

    snapshot =
      Repo.insert!(%Snapshot{
        id: id,
        instance_id: instance_id,
        instance_name: "Pilot",
        key: "managed/new-full.enc",
        storage_profile_id: local_profile(),
        node_operation_id: operation.id
      })

    directory = Path.join(System.tmp_dir!(), "bastion-retention-test-#{id}")
    on_exit(fn -> File.rm_rf!(directory) end)
    original = archive(directory, instance_id, "full")
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(test_pid, {conn.method, conn.request_path})
      Plug.Conn.send_resp(conn, 503, "unavailable")
    end)

    assert {:error, _} = ManagedSnapshots.store(snapshot, original)
    assert_receive {"PUT", _}
    refute_receive {"DELETE", _}
    assert Repo.get!(Snapshot, old.id).status == "ok"

    snapshot =
      Snapshot
      |> Repo.get!(id)
      |> Ecto.Changeset.change(status: "pending", error: nil)
      |> Repo.update!()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(test_pid, {conn.method, conn.request_path})
      status = if conn.method == "DELETE", do: 503, else: 200
      Plug.Conn.send_resp(conn, status, "")
    end)

    assert {:ok, saved} = ManagedSnapshots.store(snapshot, original)
    assert saved.status == "ok"
    assert saved.error =~ "временный сбой"
    assert_receive {"PUT", _}
    assert_receive {"DELETE", "/backups/managed/old-full.enc"}
    assert Repo.get!(Snapshot, old.id).status == "ok"

    Req.Test.stub(Bastion.Http, fn conn ->
      send(test_pid, {conn.method, conn.request_path})
      Plug.Conn.send_resp(conn, 204, "")
    end)

    assert :ok =
             Bastion.ManagedSnapshots.Worker.perform(%Oban.Job{
               args: %{"prune_instance_id" => instance_id}
             })

    assert_receive {"DELETE", "/backups/managed/old-full.enc"}
    assert Repo.get!(Snapshot, old.id).status == "obsolete"
    assert Repo.get!(Snapshot, dump.id).status == "ok"

    assert %{id: ^id, status: "ok", error: nil, restore_checked_at: nil} =
             ManagedSnapshots.latest(instance_id)
  end

  test "a local archive remains readable after switching to external S3 without an env key" do
    System.delete_env("MANAGED_BACKUP_ENCRYPTION_KEY")

    {:ok, local} = BackupStorage.save(%{"mode" => "local"})
    {:ok, node, token} = Nodes.create_node("local-storage")
    {:ok, _, _} = Nodes.register(token, 1)
    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)

    :ok =
      Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.2.0",
        "metrics" => %{},
        "instances" => [],
        "infrastructure" => %{"ready" => true}
      })

    instance = Bastion.Instances.get_instance(instance_id)
    assert {:ok, snapshot} = ManagedSnapshots.start(instance, "owner")
    assert snapshot.storage_profile_id == local.id

    assert {:ok, external} =
             BackupStorage.save(%{
               "mode" => "external",
               "url" => "https://external.test",
               "bucket" => "external",
               "access_key" => "external-key",
               "password" => "new-secret"
             })

    test_pid = self()
    path = "/backups/" <> snapshot.key

    Req.Test.stub(Bastion.Http, fn
      %{method: "PUT", request_path: "/backups"} = conn ->
        Plug.Conn.send_resp(conn, 200, "")

      %{method: "PUT", request_path: ^path} = conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn, length: 100_000)
        send(test_pid, {:stored, body})
        Plug.Conn.send_resp(conn, 200, "")
    end)

    directory = Path.join(System.tmp_dir!(), "bastion-storage-test-#{snapshot.id}")
    on_exit(fn -> File.rm_rf!(directory) end)
    original = archive(directory, instance_id, "local")
    assert {:ok, saved} = ManagedSnapshots.store(snapshot, original)
    assert_receive {:stored, ciphertext}

    Req.Test.stub(Bastion.Http, fn %{method: "GET", request_path: ^path} = conn ->
      Plug.Conn.send_resp(conn, 200, ciphertext)
    end)

    restored = Path.join(directory, "restored.tar.gz")
    assert :ok = ManagedSnapshots.fetch(saved, restored)
    assert File.read!(restored) == File.read!(original)

    external_id = Ecto.UUID.generate()

    {:ok, _placement} =
      Nodes.prepare_instance(node.id, external_id, "External", %{}, "external", 18081)

    assert {:ok, external_snapshot} =
             ManagedSnapshots.start(Bastion.Instances.get_instance(external_id), "owner")

    assert external_snapshot.storage_profile_id == external.id
    external_path = "/external/" <> external_snapshot.key

    Req.Test.stub(Bastion.Http, fn %{method: "PUT", request_path: ^external_path} = conn ->
      assert [authorization] = Plug.Conn.get_req_header(conn, "authorization")
      assert authorization =~ "Credential=external-key/"
      Plug.Conn.send_resp(conn, 200, "")
    end)

    external_archive = archive(directory, external_id, "external")
    assert {:ok, %{status: "ok"}} = ManagedSnapshots.store(external_snapshot, external_archive)
  end

  test "confirmed deletion requires stopped placement and released domains, then retires only its placement" do
    {:ok, node, token} = Nodes.create_node("deletion-pilot")
    {:ok, _, _} = Nodes.register(token, 1)
    first = Ecto.UUID.generate()
    second = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, first, "First", %{}, "first", 18080)
    {:ok, _} = Nodes.prepare_instance(node.id, second, "Second", %{}, "second", 18081)

    assert {:error, :instance_mismatch} =
             Nodes.queue(first, "instance_delete", "owner", %{"confirm_instance_id" => second})

    assert {:error, :not_confirmed_stopped} =
             Nodes.queue(first, "instance_delete", "owner", %{"confirm_instance_id" => first})

    {:ok, stop} = Nodes.queue(first, "stop", "owner")

    {:ok, _} =
      Nodes.update_operation(node.id, stop.id, "command_result", %{
        "status" => "ok",
        "result" => %{}
      })

    :ok =
      Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.2.0",
        "metrics" => %{},
        "instances" => [
          %{"instance_id" => first, "placement_revision" => 1, "status" => "stopped"}
        ],
        "infrastructure" => %{"ready" => true}
      })

    {:ok, domain} =
      Bastion.Domains.create_domain(%{
        "hostname" => "delete.example.test",
        "dns_mode" => "external"
      })

    {:ok, binding} = Bastion.Domains.reserve(domain.id, first, "site", true)

    assert {:error, :active_domain_bindings} =
             Nodes.queue(first, "instance_delete", "owner", %{"confirm_instance_id" => first})

    assert {:ok, _} = Bastion.Domains.release(binding.id)

    assert {:ok, operation} =
             Nodes.queue(first, "instance_delete", "owner", %{"confirm_instance_id" => first})

    assert {:error, :busy} = Nodes.queue(first, "start", "owner")

    assert {:error, :invalid_delete_result} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{"deleted" => true, "instance_id" => second}
             })

    payload = %{"status" => "ok", "result" => %{"deleted" => true, "instance_id" => first}}

    assert {:ok, %{status: "ok"}} =
             Nodes.update_operation(node.id, operation.id, "command_result", payload)

    assert is_nil(Nodes.placement_for(first))
    assert Nodes.placement_for(second)

    assert {:ok, %{status: "ok"}} =
             Nodes.update_operation(node.id, operation.id, "command_result", payload)

    assert {:error, :placement_not_found} = Nodes.queue(first, "start", "owner")
  end

  test "new full copy preserves its predecessor until restore verification is recorded" do
    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      send(test_pid, {:storage, conn.method, conn.request_path})
      Plug.Conn.send_resp(conn, 204, "")
    end)

    {:ok, node, _} = Nodes.create_node("retention")
    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)

    previous = stored_full(instance_id, "previous", DateTime.add(DateTime.utc_now(), -86_400))

    historical_dump =
      instance_id
      |> stored_full("postgres", DateTime.add(DateTime.utc_now(), -90_000))
      |> Ecto.Changeset.change(kind: "postgres")
      |> Repo.update!()

    current = stored_full(instance_id, "current", DateTime.utc_now())
    assert Repo.get!(Snapshot, previous.id).status == "ok"
    refute_receive {:storage, "DELETE", _}

    assert {:error, :restore_evidence_required} =
             ManagedSnapshots.confirm_restore(current.id, "owner", "")

    assert {:ok, checked} =
             ManagedSnapshots.confirm_restore(current.id, "owner", "isolated drill #42")

    assert checked.restore_checked_by == "owner"
    assert checked.restore_evidence == "isolated drill #42"
    assert checked.restore_checked_at
    assert Repo.get!(Snapshot, previous.id).status == "obsolete"
    assert_receive {:storage, "DELETE", _}
    assert Repo.get!(Snapshot, current.id).status == "ok"
    assert Repo.get!(Snapshot, historical_dump.id).status == "ok"
    assert ManagedSnapshots.last_restore_checked(instance_id).id == current.id
  end

  test "newer verified restore point cannot be replaced by older approval and failed cleanup can retry" do
    Req.Test.stub(Bastion.Http, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)
    {:ok, node, _} = Nodes.create_node("retention-retry")
    instance_id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, instance_id, "Pilot", %{}, "pilot", 18080)
    old = stored_full(instance_id, "old", DateTime.add(DateTime.utc_now(), -86_400))
    fresh = stored_full(instance_id, "fresh", DateTime.utc_now())

    assert {:ok, checked} =
             ManagedSnapshots.confirm_restore(fresh.id, "owner", "isolated drill #99")

    assert checked.error =~ "временный сбой"
    assert Repo.get!(Snapshot, old.id).status == "ok"

    assert {:error, :newer_restore_verified} =
             ManagedSnapshots.confirm_restore(old.id, "owner", "older drill #88")

    Req.Test.stub(Bastion.Http, fn conn -> Plug.Conn.send_resp(conn, 204, "") end)

    assert {:ok, repeated} =
             ManagedSnapshots.confirm_restore(fresh.id, "another owner", "ignored retry")

    assert repeated.error == nil
    assert repeated.restore_checked_by == "owner"
    assert Repo.get!(Snapshot, old.id).status == "obsolete"
  end

  test "automated restore records separate evidence without approving cleanup" do
    Application.put_env(:bastion, :recovery_drill_ssh_config, "isolated-test")
    Application.put_env(:bastion, :recovery_drill_adapter, __MODULE__)

    on_exit(fn ->
      Application.delete_env(:bastion, :recovery_drill_ssh_config)
      Application.delete_env(:bastion, :recovery_drill_adapter)
    end)

    node = ready_node()
    id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Pilot", %{}, "pilot", 18080)
    snapshot = stored_full(id, "weekly-drill", DateTime.utc_now())

    dir = Path.join(System.tmp_dir!(), "restore-drill-test-" <> Ecto.UUID.generate())
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    plain = archive(dir, id, "verify")
    encrypted = Path.join(dir, "archive.enc")

    assert {_, 0} =
             System.cmd("openssl", [
               "enc",
               "-aes-256-cbc",
               "-pbkdf2",
               "-iter",
               "200000",
               "-in",
               plain,
               "-out",
               encrypted,
               "-pass",
               "env:MANAGED_BACKUP_ENCRYPTION_KEY"
             ])

    {:ok, %{sha256: sha}} = Bastion.Snapshots.Archive.digest(plain)
    snapshot |> Ecto.Changeset.change(checksum: sha) |> Repo.update!()

    Req.Test.stub(Bastion.Http, fn conn ->
      Plug.Conn.send_resp(conn, 200, File.read!(encrypted))
    end)

    assert :ok = RestoreDrillWorker.perform(%Oban.Job{args: %{"snapshot_id" => snapshot.id}})

    assert %Snapshot{
             drill_status: "ok",
             drill_result: %{"release_version" => "1.24.0", "sha256" => ^sha},
             restore_checked_at: nil
           } = ManagedSnapshots.last_drill(id)

    assert ManagedSnapshots.last_restore_checked(id) == nil
  end

  def run(path, "isolated-test", snapshot) do
    assert {:ok, %{sha256: checksum}} = Bastion.Snapshots.Archive.digest(path)
    assert checksum == snapshot.checksum

    {Jason.encode!(%{
       "status" => "ok",
       "instance_id" => snapshot.instance_id,
       "archive_sha256" => checksum,
       "release_version" => "1.24.0",
       "checks" => ~w(archive_integrity postgres_boot application_schema media_files)
     }), 0}
  end

  defp local_profile, do: Repo.insert!(%BackupStorage{mode: "local"}).id

  test "four December legacy copies and November orphan jobs remain untouched" do
    Application.delete_env(:bastion, :offsite_storage)
    node = ready_node()

    Req.Test.stub(Bastion.Http, fn conn ->
      assert conn.method == "HEAD"
      assert String.starts_with?(conn.request_path, "/backups/")
      Plug.Conn.send_resp(conn, 200, "")
    end)

    ids =
      for i <- 1..4 do
        id = Ecto.UUID.generate()
        {:ok, _} = Nodes.prepare_instance(node.id, id, "Pilot", %{}, "pilot#{i}", 18080 + i)
        old = stored_full(id, "legacy#{i}", ~U[2026-12-04 00:00:00.000000Z])
        old |> Ecto.Changeset.change(storage_profile_id: nil) |> Repo.update!()
        fresh = stored_full(id, "latest#{i}", ~U[2026-12-29 00:00:00.000000Z])

        Repo.insert!(%Oban.Job{
          worker: "Bastion.ManagedInstances.FinalizeWorker",
          queue: "default",
          state: "available",
          args: %{"operation_id" => Ecto.UUID.generate()},
          inserted_at: ~U[2026-11-29 00:00:00.000000Z]
        })

        assert {:cancel, :legacy} = prune_job(id)
        assert Repo.get!(Snapshot, old.id).status == "ok"
        assert Repo.get!(Snapshot, fresh.id).error =~ "профиля"
        fresh.storage_profile_id
      end

    free = Map.new(ids, &{&1, 50})
    report = ManagedSnapshots.Audit.report(free)
    assert length(report.legacy) == 4
    assert length(report.jobs) == 4
    assert Enum.all?(report.jobs, &(&1.decision == :orphan and &1.target_queue == "provisioning"))
    assert Enum.all?(report.capacity, &(&1.state == :low))

    Application.put_env(:bastion, :offsite_storage,
      url: "https://other.test",
      bucket: "other",
      access_key: "test",
      secret_key: "test"
    )

    for s <- report.legacy, do: assert({:cancel, :legacy} == prune_job(s.instance_id))
    assert report == ManagedSnapshots.Audit.report(free)
    assert Repo.aggregate(Oban.Job, :count) == 4
  end

  test "a second finalizer in provisioning blocks replay even when completed" do
    node = ready_node()
    id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Pilot", %{}, "pilot", 18080)

    {:ok, op} =
      Nodes.queue_deferred(id, "backup", "owner", %{"backup_id" => Ecto.UUID.generate()})

    for {queue, state} <- [{"default", "available"}, {"provisioning", "completed"}] do
      Repo.insert!(%Oban.Job{
        worker: "Bastion.ManagedInstances.FinalizeWorker",
        queue: queue,
        state: state,
        args: %{"operation_id" => op.id}
      })
    end

    assert %{jobs: [%{duplicate: true, decision: :check_duplicate}]} =
             ManagedSnapshots.Audit.report()

    assert Repo.get!(Nodes.Operation, op.id).status == op.status
    assert Repo.aggregate(Oban.Job, :count) == 2
  end

  test "hold, missing latest, denied delete, temporary failure and already absent predecessor" do
    node = ready_node()
    id = Ecto.UUID.generate()
    {:ok, _} = Nodes.prepare_instance(node.id, id, "Pilot", %{}, "pilot", 18080)
    old = stored_full(id, "prior", DateTime.add(DateTime.utc_now(), -3600))
    fresh = stored_full(id, "current", DateTime.utc_now())
    op = Repo.get!(Nodes.Operation, old.node_operation_id)
    op |> Ecto.Changeset.change(status: "running") |> Repo.update!()

    Req.Test.stub(Bastion.Http, fn conn ->
      assert conn.method == "HEAD"
      Plug.Conn.send_resp(conn, 200, "")
    end)

    assert {:cancel, :held} = prune_job(id)
    Repo.get!(Nodes.Operation, op.id) |> Ecto.Changeset.change(status: "ok") |> Repo.update!()

    for {head, delete, result} <- [
          {404, nil, {:cancel, :missing}},
          {200, 403, {:cancel, :access}},
          {200, 503, {:error, :snapshot_cleanup_temporary}},
          {200, 404, :ok}
        ] do
      Req.Test.stub(Bastion.Http, fn
        %{method: "HEAD", request_path: "/backups/managed/current.enc"} = conn ->
          Plug.Conn.send_resp(conn, head, "")

        %{method: "DELETE", request_path: "/backups/managed/prior.enc"} = conn ->
          Plug.Conn.send_resp(conn, delete, "")
      end)

      assert Repo.get!(Snapshot, old.id).status == "ok"
      assert prune_job(id) == result
      assert Repo.get!(Snapshot, fresh.id).status == "ok"
    end

    assert Repo.get!(Snapshot, old.id).status == "obsolete"
    assert Repo.get!(Snapshot, fresh.id).error == nil
  end

  defp prune_job(id),
    do: Bastion.ManagedSnapshots.Worker.perform(%Oban.Job{args: %{"prune_instance_id" => id}})

  defp stored_full(instance_id, label, at) do
    id = Ecto.UUID.generate()
    {:ok, operation} = Nodes.queue_deferred(instance_id, "backup", "owner", %{"backup_id" => id})
    operation |> Ecto.Changeset.change(status: "ok") |> Repo.update!()

    %Snapshot{
      id: id,
      instance_id: instance_id,
      instance_name: "Pilot",
      node_operation_id: operation.id,
      key: "managed/#{label}.enc",
      storage_profile_id: if(label != "weekly-drill", do: local_profile()),
      status: "ok",
      checksum: String.duplicate("a", 64),
      size: 100,
      integrity_checked_at: at,
      finished_at: at,
      inserted_at: at
    }
    |> Repo.insert!()
  end

  defp ready_node do
    {:ok, node, _} = Nodes.create_node("backup-test")
    node
  end

  defp archive(directory, id, value) do
    source = Path.join(directory, value)

    names =
      ~w(project/.package-sha256 project/.env project/docker-compose.yml project/deploy/nginx/gateway.conf.template project/release-manifest.json project/reservation.json volumes/postgres_prod_data.tar volumes/s3_data.tar volumes/public_site_state.tar volumes/instance_backups.tar)

    files =
      Map.new(names, fn name ->
        path = Path.join(source, name)
        File.mkdir_p!(Path.dirname(path))
        content = if name == "project/release-manifest.json", do: "release", else: value
        File.write!(path, content)

        {name,
         %{
           "size" => byte_size(content),
           "sha256" => :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
         }}
      end)

    manifest = %{
      "schema_version" => 1,
      "instance_id" => id,
      "project_name" => "pilot",
      "placement_revision" => 1,
      "captured_at" => "2026-11-28T00:00:00Z",
      "release_version" => "1.24.0",
      "release_manifest_sha256" => files["project/release-manifest.json"]["sha256"],
      "files" => files
    }

    File.write!(Path.join(source, "manifest.json"), Jason.encode!(manifest))
    output = Path.join(directory, "#{value}.tar.gz")

    {_, 0} =
      System.cmd("tar", ["-C", source, "-czf", output, "manifest.json", "project", "volumes"])

    output
  end
end
