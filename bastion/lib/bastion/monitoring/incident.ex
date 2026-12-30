defmodule Bastion.Monitoring.Incident do
  use Ecto.Schema

  schema "monitor_incidents" do
    field :scope, :string
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :version, :integer
    field :facts, :map
  end
end
