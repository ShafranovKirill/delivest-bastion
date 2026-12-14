defmodule Bastion.Nodes.Operation do
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @statuses ~w(pending running waiting_external ok error unknown)

  schema "node_operations" do
    belongs_to :node, Bastion.Nodes.Node
    belongs_to :instance, Bastion.Instances.Instance
    belongs_to :placement, Bastion.Nodes.Placement
    field :placement_revision, :integer
    field :action, :string
    field :args, :map, default: %{}
    field :status, :string, default: "pending"
    field :progress, :map, default: %{}
    field :result, :map, default: %{}
    field :requested_by, :string
    field :request_key, :string
    field :acknowledged_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(operation, attrs) do
    operation
    |> cast(attrs, [:action, :args, :status, :requested_by])
    |> validate_required([:action, :status])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint(:instance_id, name: :node_operations_one_unresolved_per_instance)
  end

  def on_current_placement do
    from o in __MODULE__,
      as: :operation,
      join: p in Bastion.Nodes.Placement,
      on:
        p.id == o.placement_id and p.node_id == o.node_id and p.instance_id == o.instance_id and
          p.revision == o.placement_revision and p.state == "active",
      join: i in Bastion.Instances.Instance,
      on: i.id == p.instance_id and i.transport == "node"
  end
end
