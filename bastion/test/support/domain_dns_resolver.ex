defmodule Bastion.TestDomainDNS do
  def addresses(hostname) do
    if pid = Application.get_env(:bastion, :test_dns_pid), do: send(pid, {:dns_lookup, hostname})
    Application.fetch_env!(:bastion, :test_domain_addresses)
  end

  def authoritative_addresses(hostname, _zone) do
    if pid = Application.get_env(:bastion, :test_dns_pid),
      do: send(pid, {:dns_authoritative_lookup, hostname})

    Application.get_env(:bastion, :test_authoritative_addresses) ||
      Application.fetch_env!(:bastion, :test_domain_addresses)
  end

  def addresses_with_status(hostname) do
    if pid = Application.get_env(:bastion, :test_dns_pid), do: send(pid, {:dns_lookup, hostname})

    Application.get_env(:bastion, :test_public_dns_status) ||
      Application.fetch_env!(:bastion, :test_domain_addresses)
  end

  def txt(_hostname), do: Application.fetch_env!(:bastion, :test_domain_txt)
end
