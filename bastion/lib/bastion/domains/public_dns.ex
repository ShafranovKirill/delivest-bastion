defmodule Bastion.Domains.PublicDNS do
  @moduledoc "Public DNS observations; resolver can be replaced in isolated tests."

  @resolvers [{{1, 1, 1, 1}, 53}, {{8, 8, 8, 8}, 53}]

  def check(hostname, expected) do
    resolver = Application.get_env(:bastion, :domain_dns_resolver, __MODULE__)

    with {:ok, observed} <- resolver.addresses(hostname) do
      actual = Enum.map(observed, &canonical_ip/1) |> Enum.sort()
      wanted = Enum.map(expected, &canonical_ip/1) |> Enum.sort()
      result = %{"addresses" => actual, "expected" => wanted}
      if actual == wanted, do: {:ok, result}, else: {:error, {:dns_mismatch, result}}
    end
  end

  def check_for_create(hostname, zone, expected) do
    resolver = Application.get_env(:bastion, :domain_dns_resolver, __MODULE__)
    authoritative_result = resolver.authoritative_addresses(hostname, zone || hostname)
    public_result = resolver.addresses_with_status(hostname)
    {authoritative, authoritative_status} = observation(authoritative_result)
    {public, public_status} = observation(public_result)
    wanted = Enum.map(expected, &canonical_ip/1) |> Enum.sort()

    reason =
      cond do
        authoritative_status == "timeout" -> "authoritative_timeout"
        authoritative_status == "nxdomain" -> "authoritative_missing"
        authoritative_status != "resolved" -> "authoritative_lookup_failed"
        authoritative == [] -> "authoritative_missing"
        authoritative != wanted -> "authoritative_mismatch"
        public_status == "timeout" -> "public_timeout"
        public_status == "nxdomain" -> "public_negative_cache"
        public_status != "resolved" -> "public_lookup_failed"
        public != wanted -> "resolver_pending"
        true -> nil
      end

    observed = %{
      "authoritative" => authoritative,
      "authoritative_status" => authoritative_status,
      "public" => public,
      "addresses" => public,
      "public_status" => public_status,
      "expected" => wanted,
      "reason" => reason
    }

    if reason, do: {:error, {:dns_mismatch, observed}}, else: {:ok, observed}
  end

  defp observation({:ok, addresses}),
    do: {Enum.map(addresses, &canonical_ip/1) |> Enum.sort(), "resolved"}

  defp observation({:error, :nxdomain}), do: {[], "nxdomain"}
  defp observation({:error, {:dns_lookup_failed, :timeout}}), do: {[], "timeout"}
  defp observation({:error, :timeout}), do: {[], "timeout"}
  defp observation({:error, _}), do: {[], "error"}

  def authoritative_addresses(hostname, zone) do
    nameservers =
      zone
      |> nameserver_for()
      |> Enum.flat_map(fn name ->
        case :inet.getaddr(name, :inet) do
          {:ok, ip} -> [{ip, 53}]
          _ -> []
        end
      end)

    case nameservers do
      [_ | _] ->
        with {:ok, a} <- lookup(hostname, :a, nameservers, :error, false),
             {:ok, aaaa} <- lookup(hostname, :aaaa, nameservers, :error, false) do
          {:ok, Enum.uniq(Enum.map(a ++ aaaa, &(:inet.ntoa(&1) |> to_string())))}
        end

      _ ->
        {:error, :authoritative_nameserver_missing}
    end
  end

  defp nameserver_for(zone) do
    case :inet_res.lookup(String.to_charlist(zone), :in, :ns) do
      [_ | _] = nameservers ->
        nameservers

      [] ->
        case String.split(zone, ".", parts: 2) do
          [_, parent] -> if String.contains?(parent, "."), do: nameserver_for(parent), else: []
          _ -> []
        end
    end
  end

  def check_txt_hash(hostname, expected_hash) do
    resolver = Application.get_env(:bastion, :domain_dns_resolver, __MODULE__)

    with {:ok, values} <- resolver.txt(hostname) do
      if Enum.any?(values, fn value ->
           Plug.Crypto.secure_compare(expected_hash, :crypto.hash(:sha256, value))
         end),
         do: :ok,
         else: {:error, :ownership_unconfirmed}
    end
  end

  def addresses(hostname) do
    with {:ok, a} <- lookup(hostname, :a),
         {:ok, aaaa} <- lookup(hostname, :aaaa) do
      {:ok, Enum.uniq(Enum.map(a ++ aaaa, &(:inet.ntoa(&1) |> to_string())))}
    end
  end

  def addresses_with_status(hostname) do
    with {:ok, a} <- lookup(hostname, :a, @resolvers, :error),
         {:ok, aaaa} <- lookup(hostname, :aaaa, @resolvers, :error) do
      {:ok, Enum.uniq(Enum.map(a ++ aaaa, &(:inet.ntoa(&1) |> to_string())))}
    end
  end

  def txt(hostname) do
    with {:ok, records} <- lookup(hostname, :txt) do
      {:ok, Enum.map(records, &IO.iodata_to_binary/1)}
    end
  end

  defp lookup(hostname, type, nameservers \\ @resolvers, nxdomain \\ :empty, recurse \\ true) do
    case :inet_res.resolve(String.to_charlist(hostname), :in, type, [
           {:nameservers, nameservers},
           {:recurse, recurse},
           {:timeout, 3_000},
           {:retry, 2}
         ]) do
      {:ok, {:dns_rec, _header, _queries, answers, _authority, _additional}} ->
        {:ok, for({:dns_rr, _, ^type, :in, _, _, data, _, _, _} <- answers, do: data)}

      {:error, :nxdomain} ->
        if nxdomain == :error, do: {:error, :nxdomain}, else: {:ok, []}

      {:error, reason} ->
        {:error, {:dns_lookup_failed, reason}}
    end
  end

  defp canonical_ip(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, parsed} -> :inet.ntoa(parsed) |> to_string()
      _ -> value
    end
  end
end
