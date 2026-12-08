defmodule Bastion.BackupStorage do
  @moduledoc "Saved S3 destinations for managed backups."

  import Ecto.Changeset, except: [change: 2]
  import Ecto.Query
  use Ecto.Schema

  alias Bastion.{Credentials, Repo}

  schema "backup_storage_profiles" do
    field :mode, :string, default: "local"
    field :url, :string
    field :bucket, :string
    field :region, :string, default: "us-east-1"
    field :access_key, :string
    field :encrypted_secret, :string, redact: true
    field :password, :string, virtual: true, redact: true

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def current, do: Repo.one(from profile in __MODULE__, order_by: [desc: profile.id], limit: 1)

  def change(profile, attrs \\ %{}) do
    changeset =
      profile
      |> cast(attrs, [:mode, :url, :bucket, :region, :access_key, :password])
      |> validate_required(:mode)
      |> validate_inclusion(:mode, ~w(local external))

    if get_field(changeset, :mode) == "external" do
      changeset
      |> validate_required([:url, :bucket, :region, :access_key])
      |> validate_change(:url, &validate_endpoint/2)
      |> validate_format(:bucket, ~r/\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/)
      |> validate_format(:region, ~r/\A[a-zA-Z0-9-]+\z/)
      |> require_secret()
    else
      changeset
    end
  end

  def save(attrs) do
    current = current() || %__MODULE__{}

    profile =
      struct(
        __MODULE__,
        Map.take(current, [:mode, :url, :bucket, :region, :access_key, :encrypted_secret])
      )

    profile = %{profile | region: profile.region || "us-east-1"}
    changeset = change(profile, attrs)

    changeset =
      case get_field(changeset, :mode) do
        "external" ->
          case get_change(changeset, :password) do
            nil -> changeset
            password -> put_change(changeset, :encrypted_secret, Credentials.encrypt(password))
          end

        "local" ->
          Enum.reduce(
            [:url, :bucket, :region, :access_key, :encrypted_secret],
            changeset,
            fn field, acc ->
              put_change(acc, field, nil)
            end
          )

        _ ->
          changeset
      end

    Repo.insert(changeset)
  end

  def target(nil), do: {:ok, :offsite}
  def target(%__MODULE__{mode: "local"}), do: {:ok, :primary}

  def target(%__MODULE__{mode: "external"} = profile) do
    with {:ok, secret} <- Credentials.decrypt(profile.encrypted_secret) do
      {:ok,
       %{
         url: profile.url,
         bucket: profile.bucket,
         region: profile.region,
         access_key: profile.access_key,
         secret_key: secret
       }}
    end
  end

  def target(id) when is_integer(id), do: Repo.get!(__MODULE__, id) |> target()

  defp require_secret(changeset) do
    if get_field(changeset, :encrypted_secret),
      do: changeset,
      else: validate_required(changeset, :password)
  end

  defp validate_endpoint(field, value) do
    uri = URI.parse(value)

    if Credentials.safe_link?(value) and uri.scheme == "https" and
         uri.path in [nil, "/"] and is_nil(uri.query) and is_nil(uri.fragment) do
      []
    else
      [{field, "укажите HTTPS-адрес S3 без пути и параметров"}]
    end
  end
end
