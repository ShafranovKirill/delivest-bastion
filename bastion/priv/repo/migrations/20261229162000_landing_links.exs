defmodule Bastion.Repo.Migrations.LandingLinks do
  use Ecto.Migration

  def change do
    create table(:landing_links) do
      add :code, :string, null: false
      add :previous_id, references(:landing_links)
      add :name, :string, null: false
      add :destination, :string, null: false
      add :tags, :map, null: false
      add :placement, :string
      add :comment, :text
      add :archived, :boolean, default: false, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:landing_links, [:code])
    create index(:landing_links, [:previous_id])

    for table <- [:landing_events, :landing_leads] do
      alter table(table) do
        add :link_id, references(:landing_links)
        add :source, :text
        add :snapshot, :map
      end

      for key <- [:source, :link_id, :session_id] do
        create index(table, [key, :inserted_at])
      end
    end

    create index(:landing_leads, [:status, :inserted_at])
  end
end
