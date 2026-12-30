defmodule Bastion.Repo.Migrations.IncidentOutbox do
  use Ecto.Migration

  def change do
    alter table(:nodes) do
      add :silenced_until, :utc_datetime_usec
    end

    create table(:monitor_incidents) do
      add :scope, :string, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
      add :version, :integer, null: false
      add :facts, :map, null: false
    end

    create unique_index(:monitor_incidents, [:scope], where: "ended_at IS NULL")

    create table(:monitor_events) do
      add :incident_id, references(:monitor_incidents), null: false
      add :version, :integer, null: false
      add :at, :utc_datetime_usec, null: false
      add :kind, :string, null: false
      add :facts, :map, null: false
      add :text, :text, null: false
    end

    create unique_index(:monitor_events, [:incident_id, :version])

    create table(:monitor_deliveries) do
      add :event_id, references(:monitor_events), null: false
      add :recipient, :string, null: false
      add :status, :string, null: false
      add :first_attempt_at, :utc_datetime_usec
      add :next_at, :utc_datetime_usec
      add :attempts, :integer, default: 0, null: false
      add :message_id, :bigint
      add :error, :string
    end

    create unique_index(:monitor_deliveries, [:event_id, :recipient])
    create index(:monitor_deliveries, [:status, :next_at])
  end
end
