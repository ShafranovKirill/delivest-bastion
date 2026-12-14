defmodule Bastion.PaymentReminder do
  use Ecto.Schema

  schema "payment_reminders" do
    field :instance_id, :binary_id
    field :due_on, :date
    field :state, :string, default: "pending"
    field :attempted_at, :utc_datetime
    field :telegram_message_id, :integer
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
