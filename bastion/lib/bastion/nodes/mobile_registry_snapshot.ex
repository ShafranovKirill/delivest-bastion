defmodule Bastion.Nodes.MobileRegistrySnapshot do
  use Ecto.Schema

  @primary_key {:instance_id, :binary_id, autogenerate: false}
  schema "mobile_registry_snapshots" do
    field :placement_id, :binary_id
    field :registry_revision, :integer
    field :generation, :string
    field :pending_generation, :string
    field :digest, :string
    field :applications, {:array, :map}, default: []
    field :observed_at, :utc_datetime_usec
    field :received_at, :utc_datetime_usec
    field :sync_status, :string, default: "unsupported"
    timestamps(type: :utc_datetime_usec)
  end
end
