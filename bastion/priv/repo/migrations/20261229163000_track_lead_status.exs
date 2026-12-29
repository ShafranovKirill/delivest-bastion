defmodule Bastion.Repo.Migrations.TrackLeadStatus do
  use Ecto.Migration

  def change do
    create table(:landing_lead_changes) do
      add :lead_id, references(:landing_leads), null: false
      add :previous, :string, null: false
      add :status, :string, null: false
      add :author, :string, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:landing_lead_changes, [:lead_id, :id])
    create index(:landing_leads, [:inserted_at, :id])
  end
end
