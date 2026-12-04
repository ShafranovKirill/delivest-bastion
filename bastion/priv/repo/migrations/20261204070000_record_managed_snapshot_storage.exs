defmodule Bastion.Repo.Migrations.RecordManagedSnapshotStorage do
  use Ecto.Migration

  def change do
    alter table(:snapshots) do
      add :storage_target, :string
    end

    create constraint(:snapshots, :snapshots_valid_storage_target,
             check: "storage_target IN ('primary', 'offsite')"
           )
  end
end
