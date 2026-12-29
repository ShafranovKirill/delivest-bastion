defmodule Bastion.Monitoring.Delivery do
  use Ecto.Schema

  schema "monitor_deliveries" do
    field :event_id, :integer
    field :recipient, :string
    field :status, :string
    field :first_attempt_at, :utc_datetime_usec
    field :next_at, :utc_datetime_usec
    field :attempts, :integer
    field :message_id, :integer
    field :error, :string
  end
end
