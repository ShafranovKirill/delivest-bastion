defmodule Bastion.Repo.Migrations.AddMobileRegistryGenerations do
  use Ecto.Migration

  def change do
    alter table(:mobile_registry_snapshots) do
      add :generation, :string
      add :pending_generation, :string
    end
  end
end
