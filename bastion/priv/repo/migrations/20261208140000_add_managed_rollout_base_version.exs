defmodule Bastion.Repo.Migrations.AddManagedRolloutBaseVersion do
  use Ecto.Migration

  def change do
    alter table(:managed_rollouts) do
      add :base_version, :string
    end
  end
end
