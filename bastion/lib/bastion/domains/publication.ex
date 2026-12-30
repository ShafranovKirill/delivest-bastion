defmodule Bastion.Domains.Publication do
  @moduledoc "Publishes and reconciles provider DNS records for a reserved binding."
  alias Bastion.Domains.Binding
  alias Bastion.Repo

  def provision_managed_records(
        %Binding{domain: %{dns_mode: "regru", zone: zone, hostname: hostname}} = binding,
        addresses
      ) do
    subdomain = if hostname == zone, do: "@", else: String.trim_trailing(hostname, "." <> zone)

    Enum.reduce_while(addresses, :ok, fn address, _ ->
      type = if String.contains?(address, ":"), do: "AAAA", else: "A"

      case reg_ru().add(zone, subdomain, type, address) do
        {:ok, :already_present} ->
          {:cont, :ok}

        {:ok, _} ->
          current = Repo.get!(Binding, binding.id)
          owned = Map.get(current.owned_records, type, []) |> Enum.uniq()

          current
          |> Ecto.Changeset.change(
            owned_records: Map.put(current.owned_records, type, Enum.uniq([address | owned]))
          )
          |> Repo.update!()

          {:cont, :ok}

        error ->
          {:halt, error}
      end
    end)
  end

  def provision_managed_records(_, _), do: :ok

  def remove_owned_records(%Binding{
        domain: %{dns_mode: "regru", zone: zone, hostname: hostname},
        owned_records: owned
      }) do
    subdomain = if hostname == zone, do: "@", else: String.trim_trailing(hostname, "." <> zone)

    Enum.reduce_while(owned, :ok, fn {type, values}, _ ->
      Enum.reduce_while(values, :ok, fn value, _ ->
        case reg_ru().remove(zone, subdomain, type, value) do
          {:ok, _} -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
      |> case do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  def remove_owned_records(_), do: :ok

  defp reg_ru, do: Application.get_env(:bastion, :domain_reg_ru_adapter, Bastion.Domains.RegRu)
end
