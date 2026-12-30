defmodule Bastion.FakeManagedDNS do
  def connection_check(zone) do
    notify({:dns_zone_checked, zone})
    {:ok, %{read: true, write: true}}
  end

  def records(_zone), do: {:ok, []}

  def add(zone, subdomain, type, address) do
    record = {zone, subdomain, type, address}
    notify({:dns_add, record})

    cond do
      Application.get_env(:bastion, :test_dns_fail_add) == record ->
        {:error, :provider_unavailable}

      Application.get_env(:bastion, :test_dns_uncertain_add) == record ->
        Application.delete_env(:bastion, :test_dns_uncertain_add)

        Application.put_env(:bastion, :test_dns_existing, [
          record | Application.get_env(:bastion, :test_dns_existing, [])
        ])

        {:error, :write_outcome_uncertain}

      record in Application.get_env(:bastion, :test_dns_existing, []) ->
        {:ok, :already_present}

      true ->
        {:ok, %{}}
    end
  end

  def remove(_zone, _subdomain, _type, _address), do: {:ok, %{}}

  defp notify(event) do
    if pid = Application.get_env(:bastion, :test_dns_pid), do: send(pid, event)
  end
end
