defmodule Bastion.MobileRegistryTest do
  use Bastion.DataCase, async: false

  alias Bastion.MobileRegistry
  alias Bastion.Nodes

  defp placement(name, port) do
    {:ok, node, _} = Nodes.create_node(name)
    id = Ecto.UUID.generate()
    {:ok, placement} = Nodes.prepare_instance(node.id, id, name, %{}, name, port)
    placement = placement |> Ecto.Changeset.change(state: "active") |> Repo.update!()
    {node, placement}
  end

  defp snapshot(placement, revision, apps) do
    %{
      "instance_id" => placement.instance_id,
      "placement_revision" => placement.revision,
      "registry_revision" => revision,
      "format_version" => 1,
      "observed_at" => "2026-12-01T10:00:00Z",
      "applications" => apps
    }
  end

  defp app(package) do
    %{
      "app_id" => "shop",
      "application_id" => package,
      "brand" => "Shop",
      "environment" => "production",
      "api_domain" => "api.example.org",
      "links_domain" => "shop.example.org",
      "certificate_fingerprints" => [],
      "push_project_id" => nil,
      "rustore_url" => nil,
      "published_version" => nil,
      "api_contract_version" => 1
    }
  end

  test "empty, duplicate, stale and conflicting revisions keep the confirmed snapshot" do
    {node, placement} = placement("pilot", 18_080)
    first = snapshot(placement, 4, [app("org.example.shop")])
    assert {:ok, :accepted} = MobileRegistry.receive_snapshot(node.id, first)
    assert {:ok, :duplicate} = MobileRegistry.receive_snapshot(node.id, first)
    assert {:ok, :stale} = MobileRegistry.receive_snapshot(node.id, snapshot(placement, 3, []))
    assert length(MobileRegistry.get(placement.instance_id).applications) == 1

    assert {:ok, :revision_conflict} =
             MobileRegistry.receive_snapshot(node.id, snapshot(placement, 4, []))

    assert MobileRegistry.get(placement.instance_id).sync_status == "conflict"
    assert length(MobileRegistry.get(placement.instance_id).applications) == 1
    assert {:ok, :accepted} = MobileRegistry.receive_snapshot(node.id, snapshot(placement, 5, []))
    assert MobileRegistry.get(placement.instance_id).applications == []
  end

  test "only active placement can update and package ownership is unique" do
    {node, placement} = placement("first", 18_080)
    {other_node, other} = placement("second", 18_081)
    package = app("org.example.same")

    assert {:ok, :accepted} =
             MobileRegistry.receive_snapshot(node.id, snapshot(placement, 1, [package]))

    assert {:error, :stale_placement} =
             MobileRegistry.receive_snapshot(other_node.id, snapshot(placement, 2, []))

    assert {:ok, :package_conflict} =
             MobileRegistry.receive_snapshot(other_node.id, snapshot(other, 1, [package]))

    assert MobileRegistry.get(other.instance_id).sync_status == "conflict"
  end

  test "read failure preserves confirmed applications" do
    {node, placement} = placement("pilot", 18_080)

    assert {:ok, :accepted} =
             MobileRegistry.receive_snapshot(
               node.id,
               snapshot(placement, 1, [app("org.example.shop")])
             )

    MobileRegistry.observe(placement.instance_id, placement.id, %{"status" => "unavailable"})
    saved = MobileRegistry.get(placement.instance_id)
    assert saved.sync_status == "source_unavailable"
    assert length(saved.applications) == 1
  end

  test "lower revision needs an explicit generation for the active placement" do
    {node, placement} = placement("pilot", 18_080)
    original = snapshot(placement, 10, [app("org.example.shop")])
    assert {:ok, :accepted} = MobileRegistry.receive_snapshot(node.id, original)
    assert {:ok, :stale} = MobileRegistry.receive_snapshot(node.id, snapshot(placement, 2, []))
    assert {:ok, generation} = MobileRegistry.request_reconcile(placement)
    assert {:error, :stale_generation} = MobileRegistry.receive_snapshot(node.id, original)
    restored = Map.put(snapshot(placement, 2, []), "registry_generation", generation)
    assert {:ok, :accepted} = MobileRegistry.receive_snapshot(node.id, restored)
    assert MobileRegistry.get(placement.instance_id).applications == []
    assert {:error, :stale_generation} = MobileRegistry.receive_snapshot(node.id, original)
    assert {:ok, :duplicate} = MobileRegistry.receive_snapshot(node.id, restored)
  end
end
