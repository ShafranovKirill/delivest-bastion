defmodule Bastion.Monitoring.Event do
  use Ecto.Schema

  schema "monitor_events" do
    field :incident_id, :integer
    field :version, :integer
    field :at, :utc_datetime_usec
    field :kind, :string
    field :facts, :map
    field :text, :string
  end
end
