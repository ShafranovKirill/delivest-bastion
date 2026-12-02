defmodule Bastion.FranchiseOverview do
  @moduledoc """
  The rows of the overview: the public state of the site and the installed release of every
  franchise, managed or legacy.

  Managed sites are judged by the fresh external HTTPS check of the storefront. Legacy sites
  keep the existing rules of `Health` and `Images`. A placement or a heartbeat never makes a
  site available on its own, and a missing heartbeat never turns a fresh successful check
  into an error.
  """

  alias Bastion.{Fleet, Health, Maintenance, Nodes, Versions}
  alias Bastion.Instances.Instance

  @states [:down, :unknown, :maintenance, :stopped, :ok]

  @doc "The rows in display order: problems first, then by name."
  def rows(instances, now \\ DateTime.utc_now()) do
    placements = Nodes.active_placements()
    versions = Versions.for_instances(instances, placements: placements)

    instances
    |> Enum.map(&row(&1, placements[&1.id], versions[&1.id], now))
    |> Enum.sort_by(&{state_rank(&1.state), String.downcase(&1.instance.name)})
  end

  @doc "One row, usable on a detail page or in a test without the whole list."
  def row(%Instance{} = instance, placement, version, now \\ DateTime.utc_now()) do
    state = site_state(instance, now)

    %{
      instance: instance,
      state: state,
      state_label: state_label(state),
      checked_at: instance.checked_at,
      reason: reason(instance, state),
      version: version,
      placement: placement,
      admin_url: BastionWeb.InstanceLive.Links.server_url(Map.get(instance.hosts || %{}, "api")),
      site_url: BastionWeb.InstanceLive.Links.client_url(Map.get(instance.hosts || %{}, "site"))
    }
  end

  @doc "Available, unavailable, no fresh data, stopped or under maintenance."
  def site_state(%Instance{desired_state: "stopped"}, _now), do: :stopped

  def site_state(%Instance{stopped_at: stopped}, _now) when not is_nil(stopped), do: :stopped

  def site_state(%Instance{} = instance, now) do
    cond do
      Maintenance.active?(instance, now) -> :maintenance
      instance.transport == "node" -> Fleet.public_state(instance, "site", now)
      true -> legacy_state(instance, now)
    end
  end

  def state_label(:ok), do: "Работает"
  def state_label(:down), do: "Недоступен"
  def state_label(:unknown), do: "Нет свежих данных"
  def state_label(:stopped), do: "Остановлен"
  def state_label(:maintenance), do: "Обслуживание"

  def state_rank(state), do: Enum.find_index(@states, &(&1 == state)) || 0

  defp legacy_state(instance, now) do
    check = Map.get(instance.external || %{}, "site")

    cond do
      fresh?(instance.checked_at, now) ->
        case check do
          %{"ok" => true} -> :ok
          %{"ok" => false} -> :down
          _ -> :unknown
        end

      is_nil(instance.checked_at) and instance.online ->
        if Health.evaluate(instance, now).level == :ok, do: :ok, else: :unknown

      true ->
        :unknown
    end
  end

  # A short, safe explanation for an unavailable site: what the check itself reported.
  defp reason(instance, :down),
    do: check_reason(Map.get(instance.external || %{}, "site"))

  defp reason(_instance, _state), do: nil

  defp check_reason(%{"error" => error}) when is_binary(error), do: truncate(error)
  defp check_reason(%{"status" => status}) when is_integer(status), do: "HTTP #{status}"
  defp check_reason(%{"status" => status}) when is_binary(status), do: truncate(status)
  defp check_reason(_), do: nil

  defp truncate(text), do: String.slice(text, 0, 120)

  # External checks are fresh for three minutes, the same window `Fleet` uses.
  defp fresh?(nil, _now), do: false

  defp fresh?(%DateTime{} = at, now),
    do: DateTime.diff(now, at) in -30..179

  defp fresh?(at, now) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _} -> fresh?(at, now)
      _ -> false
    end
  end

  defp fresh?(_, _), do: false
end
