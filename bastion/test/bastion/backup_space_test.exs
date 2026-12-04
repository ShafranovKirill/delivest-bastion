defmodule Bastion.BackupSpaceTest do
  use Bastion.DataCase, async: false
  use Oban.Testing, repo: Bastion.Repo

  import Bastion.Fixtures

  alias Bastion.{Backups, BackupSpace, Instances, ManagedSnapshots, Nodes, Snapshots}

  @gib 1024 * 1024 * 1024

  setup do
    keys = [:backup_free_space_probe, :telegram_bot_token, :telegram_chat_id]
    previous = Enum.map(keys, &{&1, Application.fetch_env(:bastion, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:bastion, key, value)
        {key, :error} -> Application.delete_env(:bastion, key)
      end)
    end)
  end

  test "2 GiB is sufficient, less is blocked, and an unreadable disk blocks safely" do
    probe({:ok, 2 * @gib})
    assert :ok = BackupSpace.check("admin")

    probe({:ok, 2 * @gib - 1})
    assert {:error, :backup_disk_low} = BackupSpace.check("admin")

    probe({:error, :df_failed})
    assert {:error, :backup_disk_unknown} = BackupSpace.check("admin")
    refute_enqueued(worker: BackupSpace)
  end

  test "scheduled backups send a single Telegram warning for the day" do
    Application.put_env(:bastion, :telegram_bot_token, "bot")
    Application.put_env(:bastion, :telegram_chat_id, 42)

    test_pid = self()

    Req.Test.stub(Bastion.Http, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:telegram, Jason.decode!(body)})
      Req.Test.json(conn, %{"ok" => true, "result" => %{}})
    end)

    probe({:ok, div(3 * @gib, 2)})
    assert {:error, :backup_disk_low} = BackupSpace.check("расписание")

    probe({:ok, @gib})
    assert {:error, :backup_disk_low} = BackupSpace.check("расписание")

    [job] = all_enqueued(worker: BackupSpace)
    assert job.args["available_bytes"] == div(3 * @gib, 2)
    assert :ok = perform_job(BackupSpace, job.args)
    assert_received {:telegram, %{"chat_id" => 42, "text" => text}}
    assert text =~ "свободно 1,50 ГиБ, нужно минимум 2 ГиБ"

    job
    |> Ecto.Changeset.change(state: "completed", completed_at: DateTime.utc_now())
    |> Repo.update!()

    assert {:error, :backup_disk_low} = BackupSpace.check("расписание")
    refute_enqueued(worker: BackupSpace)
  end

  test "legacy manual backups, full snapshots, and backups before updates do not start on a full disk" do
    probe({:ok, @gib})

    instance = %{
      instance_fixture()
      | online: true,
        actions: ["backup", "restore", "full_backup"]
    }

    assert {:error, "на диске Бастиона свободно меньше 2 ГиБ"} = Backups.start(instance, "admin")
    assert {:error, :backup_disk_low} = Snapshots.start(instance, "admin")

    assert {:error, "на диске Бастиона свободно меньше 2 ГиБ"} =
             Backups.prepare_for_update(instance, "admin")

    assert Instances.list_commands(instance.id) == []
    assert Backups.list(instance.id) == []
    assert Snapshots.current(instance.id) == nil
  end

  test "legacy agent capabilities on a managed franchise never schedule a legacy snapshot" do
    agent = instance_fixture()
    assert Snapshots.supported?(agent)

    {:ok, node, _token} = Nodes.create_node("Backup node")
    managed_id = Ecto.UUID.generate()

    assert {:ok, _placement} =
             Nodes.prepare_instance(
               node.id,
               managed_id,
               "Managed franchise",
               %{},
               "managed",
               18080
             )

    Instances.get_instance(managed_id)
    |> Ecto.Changeset.change(actions: agent.actions)
    |> Repo.update!()

    assert :ok = Snapshots.run_daily()
    assert_enqueued(worker: Snapshots.Worker, args: %{instance_id: agent.id})
    refute_enqueued(worker: Snapshots.Worker, args: %{instance_id: managed_id})
    assert_enqueued(worker: ManagedSnapshots.Worker, args: %{instance_id: managed_id})
  end

  defp probe(result),
    do: Application.put_env(:bastion, :backup_free_space_probe, fn -> result end)
end
