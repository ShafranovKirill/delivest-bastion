defmodule Bastion.Repo.Migrations.CreateMobileRegistrySnapshots do
  use Ecto.Migration

  def change do
    create table(:mobile_registry_snapshots, primary_key: false) do
      add :instance_id, references(:instances, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :placement_id, references(:placements, type: :binary_id, on_delete: :nilify_all)
      add :registry_revision, :bigint
      add :digest, :string
      add :applications, {:array, :map}, null: false, default: []
      add :observed_at, :utc_datetime_usec
      add :received_at, :utc_datetime_usec
      add :sync_status, :string, null: false, default: "unsupported"
      timestamps(type: :utc_datetime_usec)
    end

    create index(:mobile_registry_snapshots, [:placement_id])
  end
end
