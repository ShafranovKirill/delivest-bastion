defmodule Bastion.Repo.Migrations.MinuteChecks do
  use Ecto.Migration

  def change do
    alter table(:nodes) do
      add :registered_at, :utc_datetime_usec
      add :probe_session, :uuid
      add :ping_supported, :boolean, null: false, default: false
    end

    create table(:check_cycles, primary_key: false) do
      add :minute, :utc_datetime, primary_key: true
      add :expected, :integer
      add :state, :string, null: false
    end

    create table(:minute_checks) do
      add :minute, :utc_datetime, null: false
      add :kind, :string, null: false
      add :target_id, :uuid, null: false
      add :node_id, :uuid
      add :revision, :integer, null: false
      add :state, :string, null: false
      add :started_at, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec
      add :duration_ms, :integer
      add :facts, :map
    end

    create unique_index(:minute_checks, [:kind, :target_id, :minute, :revision])
    create index(:minute_checks, [:minute, :state])
  end
end
