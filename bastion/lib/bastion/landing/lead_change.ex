defmodule Bastion.Landing.LeadChange do
  use Ecto.Schema

  schema "landing_lead_changes" do
    field :lead_id, :id
    field :previous, :string
    field :status, :string
    field :author, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
