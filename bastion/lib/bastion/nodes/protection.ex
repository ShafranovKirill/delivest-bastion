defmodule Bastion.Nodes.Protection do
  @moduledoc "Validation and ownership boundary for host HTTP protection commands."

  import Ecto.Query
  alias Bastion.Domains.{Binding, Domain}
  alias Bastion.Repo

  @routes ~w(staff_login client_otp)
  @reasons ~w(login_abuse otp_abuse manual)

  def valid_apply_args?(args) when is_map(args) do
    keys = ~w(ban_id placement_id scope target route client_ip reason expires_at source)

    Enum.sort(Map.keys(args)) == Enum.sort(keys) and
      uuid?(args["ban_id"]) and uuid?(args["placement_id"]) and
      args["scope"] in ~w(domain route) and
      valid_hostname?(args["target"]) and
      valid_route?(args["scope"], args["route"]) and
      valid_ip?(args["client_ip"]) and
      args["reason"] in @reasons and args["source"] == "bastion" and
      valid_expiry?(args["expires_at"])
  end

  def valid_apply_args?(_), do: false

  def valid_revoke_args?(%{"ban_id" => ban_id, "placement_id" => placement_id} = args),
    do: map_size(args) == 2 and uuid?(ban_id) and uuid?(placement_id)

  def valid_revoke_args?(_), do: false

  def owned_domain?(instance_id, hostname) when is_binary(hostname) do
    Repo.exists?(
      from b in Binding,
        join: d in Domain,
        on: d.id == b.domain_id,
        where:
          b.instance_id == ^instance_id and b.state == "connected" and
            d.hostname == ^hostname
    )
  end

  def owned_domain?(_, _), do: false

  defp uuid?(value), do: match?({:ok, _}, Ecto.UUID.cast(value))

  defp valid_hostname?(value) when is_binary(value),
    do:
      byte_size(value) in 4..253 and Domain.normalize(value) == value and
        Regex.match?(~r/\A[a-z0-9][a-z0-9.-]*\.[a-z0-9-]+\z/, value)

  defp valid_hostname?(_), do: false

  defp valid_route?("domain", ""), do: true
  defp valid_route?("route", route), do: route in @routes
  defp valid_route?(_, _), do: false

  defp valid_ip?(value) when is_binary(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, {a, _, _, _}} when a in 1..223 and a not in [10, 127] -> true
      {:ok, {a, _, _, _, _, _, _, _}} when a >= 0x2000 and a < 0x4000 -> true
      _ -> false
    end
  end

  defp valid_ip?(_), do: false

  defp valid_expiry?(value) when is_binary(value) do
    with {:ok, expires, _} <- DateTime.from_iso8601(value) do
      seconds = DateTime.diff(expires, DateTime.utc_now())
      seconds in 1..3600
    else
      _ -> false
    end
  end

  defp valid_expiry?(_), do: false
end
