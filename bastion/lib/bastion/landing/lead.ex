defmodule Bastion.Landing.Lead do
  use Ecto.Schema
  import Ecto.Changeset

  schema "landing_leads" do
    field :request_id, :string
    field :session_id, :string
    field :name, :string
    field :contact, :string
    field :intent, :string
    field :status, :string, default: "new"
    field :source, :string
    field :link_id, :integer
    field :snapshot, :map
    field :attribution, :map, default: %{}
    field :telegram_recipients_captured, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(l, attrs),
    do:
      l
      |> cast(attrs, [
        :request_id,
        :session_id,
        :name,
        :contact,
        :intent,
        :status,
        :attribution,
        :source,
        :link_id,
        :snapshot
      ])
      |> validate_required([:request_id, :session_id, :contact])
end
