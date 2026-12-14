defmodule Bastion.ManagedReleaseSelectionTest do
  use ExUnit.Case, async: true

  alias Bastion.Releases.Managed
  alias Bastion.{ManagedUpdates, Nodes}

  @prefix "/repos/ShafranovKirill/delivest/releases"

  @tag :tmp_dir
  test "selects the next verified package for each installed base", %{tmp_dir: dir} do
    stub_releases(dir)

    assert {:ok, %{version: "1.27.0", base_version: "1.26.0"}} = Managed.next("1.26.0")
    assert {:ok, %{version: "1.27.1", base_version: "1.27.0"}} = Managed.next("1.27.0")
    assert {:error, :already_current} = Managed.next("1.27.1")
    assert {:error, :already_current} = Managed.next("1.28.0")
    assert {:ok, %{version: "1.27.1", base_version: "1.27.0"}} = Managed.latest_upgrade()
  end

  test "release resolution and the node command validate the same stable package syntax" do
    version = "1.2.3"

    url =
      "https://github.com/ShafranovKirill/delivest/releases/download/v1.2.3/delivest-deploy-1.2.3.tar.gz"

    sha = String.duplicate("d", 64)
    instance_id = Ecto.UUID.generate()

    release = %{version: version, url: url, sha256: sha, base_version: "1.2.2"}
    assert {:ok, ^release} = ManagedUpdates.resolve(release)

    invalid_versions =
      for invalid <- ["1.2.3-rc.1", "1.2.3+build", "1.2", "01.2.3"] do
        %{release | version: invalid, url: String.replace(url, version, invalid)}
      end

    invalid_packages = [
      %{release | url: String.replace(url, "github.com", "github.com:444")},
      %{release | url: String.replace(url, "delivest-deploy-1.2.3", "delivest-deploy-1.2.2")},
      %{release | url: url <> "?download=1"},
      %{release | url: url <> "#archive"},
      %{release | sha256: "bad"}
    ]

    for invalid <- invalid_versions ++ invalid_packages do
      assert {:error, :invalid_release} = ManagedUpdates.resolve(invalid)

      assert {:error, :invalid_action_or_args} =
               Nodes.queue_deferred(
                 instance_id,
                 "instance_update",
                 "owner",
                 ManagedUpdates.args(invalid)
               )
    end

    assert {:error, :invalid_release} = ManagedUpdates.resolve(Map.put(release, :extra, true))
    args = ManagedUpdates.args(release) |> Map.put("extra", true)

    assert {:error, :invalid_action_or_args} =
             Nodes.queue_deferred(instance_id, "instance_update", "owner", args)
  end

  @tag :tmp_dir
  test "ignores a package whose bytes differ from the published checksum", %{tmp_dir: dir} do
    stub_releases(dir, latest_digest: String.duplicate("a", 64))

    assert {:error, :no_upgrade_path} = Managed.next("1.27.0")
    assert {:error, :no_upgrade_path} = Managed.latest_upgrade()
  end

  @tag :tmp_dir
  test "still offers the preceding step when the latest step needs manual migration", %{
    tmp_dir: dir
  } do
    stub_releases(dir, compatibility: "incompatible")

    assert {:ok, %{version: "1.27.0"}} = Managed.next("1.26.0")
    assert {:error, :no_upgrade_path} = Managed.next("1.27.0")
  end

  defp stub_releases(dir, opts \\ []) do
    intermediate = package(dir, "1.27.0", "1.26.0", "compatible")
    latest = package(dir, "1.27.1", "1.27.0", Keyword.get(opts, :compatibility, "compatible"))

    Req.Test.stub(Bastion.Http, fn conn ->
      case conn.request_path do
        @prefix <> "/latest" ->
          Req.Test.json(conn, release("1.27.1", latest, opts[:latest_digest]))

        @prefix <> "/tags/v1.27.0" ->
          Req.Test.json(conn, release("1.27.0", intermediate))

        "/ShafranovKirill/delivest/releases/download/v1.27.0/delivest-deploy-1.27.0.tar.gz" ->
          Plug.Conn.send_resp(conn, 200, intermediate)

        "/ShafranovKirill/delivest/releases/download/v1.27.1/delivest-deploy-1.27.1.tar.gz" ->
          Plug.Conn.send_resp(conn, 200, latest)
      end
    end)
  end

  defp package(dir, version, base, compatibility) do
    path = Path.join(dir, version <> ".tar.gz")
    policy = Jason.encode!(%{"base_version" => base, "compatibility" => compatibility})

    :ok =
      :erl_tar.create(String.to_charlist(path), [{~c"managed-upgrade.json", policy}], [
        :compressed
      ])

    File.read!(path)
  end

  defp release(version, package, digest \\ nil) do
    digest = digest || Base.encode16(:crypto.hash(:sha256, package), case: :lower)
    name = "delivest-deploy-#{version}.tar.gz"

    %{
      "tag_name" => "v#{version}",
      "draft" => false,
      "prerelease" => false,
      "published_at" => "2026-12-07T22:54:21Z",
      "assets" => [
        %{
          "name" => name,
          "digest" => "sha256:#{digest}",
          "browser_download_url" =>
            "https://github.com/ShafranovKirill/delivest/releases/download/v#{version}/#{name}"
        }
      ]
    }
  end
end
