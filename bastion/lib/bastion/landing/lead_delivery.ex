defmodule Bastion.Landing.LeadDelivery do
  use Ecto.Schema

  schema "landing_lead_deliveries" do
    field :lead_id, :id
    field :chat_id, :string
    field :state, :string, default: "pending"
    field :attempted_at, :utc_datetime
    field :telegram_message_id, :integer
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
