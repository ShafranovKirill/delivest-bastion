defmodule Bastion.Versions do
  @moduledoc "Installed and available franchise releases shared by the operational screens."

  alias Bastion.{Images, ManagedCatalog, Nodes, Releases}
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.Placement

  def for_instances(instances, opts \\ []) do
    placements = Keyword.get_lazy(opts, :placements, &Nodes.active_placements/0)
    catalog = Keyword.get_lazy(opts, :catalog, &ManagedCatalog.latest/0)
    Map.new(instances, &{&1.id, instance_version(&1, placements[&1.id], catalog)})
  end

  def instance_version(%Instance{transport: "node"}, placement, catalog) do
    installed = installed_release(placement)

    case catalog do
      {:ok, %{version: latest}} when is_binary(latest) -> managed_version(installed, latest)
      _ -> {:unverified, installed}
    end
  end

  def instance_version(%Instance{} = instance, _placement, _catalog) do
    {installed, latest} = Images.site_versions(instance)

    case {installed, latest, Images.up_to_date?(instance)} do
      {nil, _, _} -> {:unverified, nil}
      {installed, latest, false} when is_binary(latest) -> {:available, installed, latest}
      {installed, _, false} -> {:outdated, installed}
      {installed, _, true} -> {:current, installed}
      _ -> {:unverified, installed}
    end
  end

  defp managed_version(nil, latest), do: {:unknown_installed, latest}

  defp managed_version(installed, latest) do
    if Releases.newer?(latest, installed),
      do: {:available, installed, latest},
      else: {:current, installed}
  end

  defp installed_release(%Placement{state: "active", observed_release: version})
       when is_binary(version) and version != "",
       do: version

  defp installed_release(_), do: nil

  def lines({:current, version}), do: {installed(version), "Актуальна"}
  def lines({:available, version, latest}), do: {installed(version), "Доступна #{latest}"}
  def lines({:unknown_installed, latest}), do: {installed(nil), "Доступна #{latest}"}
  def lines({:unverified, version}), do: {installed(version), "Актуальность не проверена"}
  def lines({:outdated, version}), do: {installed(version), "Есть обновление"}

  def latest_available?({:available, _installed, _latest}), do: true
  def latest_available?({:outdated, _installed}), do: true
  def latest_available?(_), do: false

  defp installed(nil), do: "Версия неизвестна"
  defp installed(version), do: "Установлена #{version}"
end
