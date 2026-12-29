defmodule Bastion.Repo.Migrations.LandingReportSnapshot do
  use Ecto.Migration

  def change do
    alter table(:landing_settings) do
      add :direct_currency, :string, size: 3
      add :sync_paid_leads, :bigint
    end
  end
end
