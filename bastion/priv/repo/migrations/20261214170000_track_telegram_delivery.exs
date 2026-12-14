defmodule Bastion.Repo.Migrations.TrackTelegramDelivery do
  use Ecto.Migration

  def change do
    alter table(:payment_reminders) do
      # The previous worker inserts rows only after a confirmed send.
      add :state, :string, null: false, default: "delivered"
      add :attempted_at, :utc_datetime
      add :telegram_message_id, :bigint
    end

    alter table(:landing_leads) do
      add :telegram_recipients_captured, :boolean, null: false, default: false
    end

    create table(:landing_lead_deliveries) do
      add :lead_id, references(:landing_leads, on_delete: :delete_all), null: false
      add :chat_id, :string, null: false
      add :state, :string, null: false, default: "pending"
      add :attempted_at, :utc_datetime
      add :telegram_message_id, :bigint
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:landing_lead_deliveries, [:lead_id, :chat_id])

    create index(:payment_reminders, [:attempted_at], where: "state = 'sending'")
    create index(:landing_lead_deliveries, [:attempted_at], where: "state = 'sending'")
  end
end
