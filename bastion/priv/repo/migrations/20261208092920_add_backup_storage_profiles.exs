defmodule Bastion.Repo.Migrations.AddBackupStorageProfiles do
  use Ecto.Migration

  def change do
    create table(:backup_storage_profiles) do
      add :mode, :string, null: false
      add :url, :string
      add :bucket, :string
      add :region, :string
      add :access_key, :string
      add :encrypted_secret, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    alter table(:snapshots) do
      add :storage_profile_id, references(:backup_storage_profiles, on_delete: :restrict)
    end
  end
end
