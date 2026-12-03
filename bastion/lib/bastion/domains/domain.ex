defmodule Bastion.Domains.Domain do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "domains" do
    field :hostname, :string
    field :zone, :string
    field :owner, :string
    field :dns_mode, :string
    field :dns_observation, :map, default: %{}
    field :https_observation, :map, default: %{}
    field :observed_at, :utc_datetime_usec
    field :state, :string, default: "free"
    field :failure_reason, :string
    field :next_step, :string
    has_many :bindings, Bastion.Domains.Binding
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(domain, attrs) do
    domain
    |> cast(attrs, [:hostname, :zone, :owner, :dns_mode, :state, :failure_reason, :next_step])
    |> update_change(:hostname, &normalize/1)
    |> update_change(:zone, &normalize/1)
    |> validate_required([:hostname], message: "Введите адрес домена")
    |> validate_length(:hostname, max: 253, message: "Адрес должен быть не длиннее 253 символов")
    |> validate_format(:hostname, ~r/\A[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\z/,
      message: "Введите адрес без протокола, порта и пути"
    )
    |> validate_change(:hostname, fn :hostname, value ->
      labels = String.split(value, ".")

      if length(labels) >= 2 and
           Enum.all?(
             labels,
             &(byte_size(&1) in 1..63 and not String.starts_with?(&1, "-") and
                 not String.ends_with?(&1, "-"))
           ),
         do: [],
         else: [hostname: "Проверьте части адреса между точками"]
    end)
    |> validate_zone()
    |> unique_constraint(:hostname, message: "Такой адрес уже есть в реестре")
    |> validate_inclusion(:dns_mode, ~w(regru external manual), message: "Выберите режим DNS")
    |> validate_inclusion(
      :state,
      ~w(free reserved waiting_dns preparing_https checking connected error)
    )
  end

  def normalize(hostname) when is_binary(hostname) do
    hostname
    |> String.trim()
    |> String.trim_trailing(".")
    |> String.downcase()
    |> then(fn name ->
      try do
        case :idna.encode(String.to_charlist(name)) do
          {:ok, encoded} -> to_string(encoded)
          encoded when is_list(encoded) -> to_string(encoded)
          _ -> name
        end
      rescue
        _ -> name
      catch
        _, _ -> name
      end
    end)
  end

  defp validate_zone(changeset) do
    if get_field(changeset, :dns_mode) == "regru" do
      zone = get_field(changeset, :zone)
      host = get_field(changeset, :hostname)

      cond do
        is_nil(zone) or zone == "" ->
          add_error(changeset, :zone, "Укажите DNS-зону в REG.RU")

        is_binary(host) and
          (host == zone or String.ends_with?(host, "." <> zone)) and
            length(String.split(zone, ".")) >= 2 ->
          changeset

        true ->
          add_error(changeset, :zone, "DNS-зона должна содержать этот адрес")
      end
    else
      changeset
    end
  end
end
