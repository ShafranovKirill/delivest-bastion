defmodule Bastion.ManagedInstancesTest do
  use Bastion.DataCase, async: false

  alias Bastion.{Domains, ManagedInstances, Nodes, Repo}
  alias Bastion.Nodes.Operation
  alias Bastion.Releases.Managed

  setup do
    Application.put_env(:bastion, :domain_dns_resolver, Bastion.TestDomainDNS)
    Application.put_env(:bastion, :domain_reg_ru_adapter, Bastion.FakeManagedDNS)
    Application.put_env(:bastion, :test_domain_addresses, {:ok, ["8.8.8.8"]})
    Application.put_env(:bastion, :test_domain_txt, {:ok, []})

    on_exit(fn ->
      Enum.each(
        ~w(domain_dns_resolver domain_reg_ru_adapter test_domain_addresses test_domain_txt test_dns_pid test_dns_fail_add test_dns_existing test_authoritative_addresses test_public_dns_status)a,
        &Application.delete_env(:bastion, &1)
      )
    end)

    Req.Test.stub(Bastion.Http, fn conn ->
      Req.Test.json(conn, %{
        "tag_name" => "v1.25.0",
        "draft" => false,
        "prerelease" => false,
        "published_at" => "2026-11-28T00:00:00Z",
        "assets" => [
          %{
            "name" => "delivest-deploy-1.25.0.tar.gz",
            "digest" => "sha256:" <> String.duplicate("a", 64),
            "browser_download_url" =>
              "https://github.com/ShafranovKirill/delivest/releases/download/v1.25.0/delivest-deploy-1.25.0.tar.gz"
          }
        ]
      })
    end)

    :ok
  end

  test "only the published immutable deployment asset is accepted" do
    assert {:ok, %{version: "1.25.0", sha256: sha}} = Managed.latest()
    assert sha == String.duplicate("a", 64)

    Req.Test.stub(Bastion.Http, fn conn ->
      Req.Test.json(conn, %{
        "tag_name" => "v1.25.0",
        "draft" => false,
        "prerelease" => false,
        "published_at" => "2026-11-28T00:00:00Z",
        "assets" => [
          %{
            "name" => "delivest-deploy-1.25.0.tar.gz",
            "digest" => "sha256:" <> String.duplicate("a", 64),
            "browser_download_url" => "https://evil.invalid/archive.tar.gz"
          }
        ]
      })
    end)

    assert {:error, :release_package_unavailable} = Managed.latest()
  end

  test "creation reserves one ID, pinned release, port and three hostnames; retry preserves them" do
    node = ready_node("pilot")
    id = Ecto.UUID.generate()
    attrs = %{"instance_id" => id, "node_id" => node.id, "name" => "Cafe", "short_name" => "cafe"}

    node = node |> Ecto.Changeset.change(maintenance: true) |> Repo.update!()
    assert {:error, :node_not_ready} = ManagedInstances.create(attrs, "owner")
    assert Nodes.operations_for(id) == []
    assert Nodes.placement_for(id) == nil
    node |> Ecto.Changeset.change(maintenance: false) |> Repo.update!()

    assert {:ok, %Operation{status: "waiting_external"} = operation, nil} =
             ManagedInstances.create(attrs, "owner")

    assert operation.args["release_version"] == "1.25.0"
    assert operation.args["site_hostname"] == "cafe.delivest.ru"
    assert operation.args["admin_hostname"] == operation.args["api_hostname"]
    assert operation.args["admin_binding_id"] == operation.args["api_binding_id"]
    assert Nodes.placement_for(id).gateway_port == operation.args["gateway_port"]
    assert length(ManagedInstances.bindings(id)) == 3

    Req.Test.stub(Bastion.Http, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)
    assert {:ok, %Operation{id: same_id}} = ManagedInstances.retry_create(id)
    assert same_id == operation.id

    assert {:error, :release_unavailable} =
             ManagedInstances.create(%{attrs | "instance_id" => Ecto.UUID.generate()}, "owner")

    operation |> Ecto.Changeset.change(status: "pending") |> Repo.update!()
    assert {:ok, %Operation{id: ^same_id}} = ManagedInstances.retry_create(id)
    operation |> Ecto.Changeset.change(status: "unknown") |> Repo.update!()
    assert {:ok, %Operation{id: ^same_id}} = ManagedInstances.retry_create(id)
    assert length(Nodes.operations_for(id)) == 1
  end

  test "cancellation before dispatch persists and stale provisioning cannot resume" do
    node = ready_node("cancel-pilot")
    id = Ecto.UUID.generate()

    attrs = %{
      "instance_id" => id,
      "node_id" => node.id,
      "name" => "Cafe",
      "short_name" => "cancel-cafe"
    }

    assert {:ok, %Operation{id: operation_id}, _} = ManagedInstances.create(attrs, "owner")
    assert {:ok, cancelled} = ManagedInstances.cancel_create(id, "admin")
    assert cancelled.id == operation_id
    assert cancelled.status == "error"
    assert cancelled.progress["stage"] == "cancelled"
    assert cancelled.progress["cancelled_by"] == "admin"
    assert cancelled.result["reason"] == "cancelled_before_dispatch"
    assert cancelled.finished_at

    assert {:error, :creation_cancelled} = ManagedInstances.retry_create(id)
    assert {:error, :creation_cancelled} = ManagedInstances.create(attrs, "owner")

    assert {:error, :cleanup_requires_failed_installation} =
             ManagedInstances.request_cleanup(id, "admin")

    assert :ok = ManagedInstances.advance(operation_id)
    assert Repo.get!(Operation, operation_id).status == "error"
    assert Nodes.pending_operations(node.id) == []
    assert Nodes.placement_for(id)
    assert length(ManagedInstances.bindings(id)) == 3
    assert {:error, :not_cancellable} = ManagedInstances.cancel_create(id, "admin")
  end

  test "cancellation refuses creation already eligible for agent dispatch" do
    node = ready_node("dispatched-pilot")
    id = Ecto.UUID.generate()

    assert {:ok, operation, _} =
             ManagedInstances.create(
               %{
                 "instance_id" => id,
                 "node_id" => node.id,
                 "name" => "Cafe",
                 "short_name" => "dispatched-cafe"
               },
               "owner"
             )

    operation
    |> Ecto.Changeset.change(status: "pending", progress: %{"stage" => "dns_ready"})
    |> Repo.update!()

    assert {:error, :not_cancellable} = ManagedInstances.cancel_create(id, "admin")
    assert Repo.get!(Operation, operation.id).status == "pending"
  end

  test "creation preview shares normalization and reports short-name conflicts" do
    assert {:error, :invalid_short_name} = ManagedInstances.validate_short_name("bad_name")
    assert {:ok, "pizza-market"} = ManagedInstances.validate_short_name(" Pizza-Market ")
    assert {:ok, _} = ManagedInstances.validate_short_name(String.duplicate("a", 57))

    assert {:error, :invalid_short_name} =
             ManagedInstances.validate_short_name(String.duplicate("a", 58))

    assert {:ok, preview} =
             ManagedInstances.preview(%{
               "short_name" => " Pizza-Market ",
               "site_hostname" => " Pizza.Example.COM. ",
               "dns_mode" => "external"
             })

    assert preview.site_hostname == "pizza.example.com"
    assert preview.api_hostname == "api-pizza-market.delivest.ru"
    assert preview.media_hostname == "media-pizza-market.delivest.ru"
    assert preview.dns_mode == "external"
    assert preview.zone == nil

    assert {:error, %{site_hostname: _}} =
             ManagedInstances.preview(%{
               "short_name" => "pizza-market",
               "site_hostname" => "api-pizza-market.delivest.ru",
               "dns_mode" => "external"
             })

    {:ok, _} =
      Domains.create_domain(%{"hostname" => "taken.example.com", "dns_mode" => "external"})

    assert {:error, %{site_hostname: _}} =
             ManagedInstances.preview(%{
               "short_name" => "pizza-market",
               "site_hostname" => "taken.example.com",
               "dns_mode" => "external"
             })

    assert {:error, %{zone: _}} =
             ManagedInstances.preview(%{
               "short_name" => "pizza-market",
               "site_hostname" => "pizza.example.com",
               "dns_mode" => "regru",
               "zone" => "other.com"
             })

    node = ready_node("preview")

    assert {:ok, operation, nil} =
             ManagedInstances.create(
               %{
                 "instance_id" => Ecto.UUID.generate(),
                 "node_id" => node.id,
                 "name" => "Pizza",
                 "short_name" => " Pizza-Market "
               },
               "owner"
             )

    assert {:error, :short_name_taken} = ManagedInstances.validate_short_name("pizza-market")
    assert MapSet.member?(ManagedInstances.active_creation_instance_ids(), operation.instance_id)
  end

  test "same creation ID replays without catalog fetch or repeated TXT proof" do
    node = ready_node("replay")
    id = Ecto.UUID.generate()

    attrs = %{
      "instance_id" => id,
      "node_id" => node.id,
      "name" => "Cafe",
      "short_name" => "cafe",
      "site_hostname" => "cafe.example.com",
      "dns_mode" => "external"
    }

    assert {:ok, operation, proof} = ManagedInstances.create(attrs, "owner")
    assert is_binary(proof)

    Req.Test.stub(Bastion.Http, fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end)

    assert {:ok, %Operation{id: same_id}, nil} = ManagedInstances.create(attrs, "owner")
    assert same_id == operation.id

    Repo.get!(Bastion.Instances.Instance, id)
    |> Ecto.Changeset.change(name: "Renamed after creation")
    |> Repo.update!()

    assert {:ok, %Operation{id: ^same_id}, nil} = ManagedInstances.create(attrs, "owner")
    assert length(Nodes.operations_for(id)) == 1
    assert length(Domains.list_domains()) == 3
    assert ManagedInstances.creation_operation(id, "owner").id == operation.id
    assert ManagedInstances.creation_operation(id, "other") == nil

    assert {:error, :already_registered} =
             ManagedInstances.create(%{attrs | "name" => "Other"}, "owner")

    assert {:error, :already_registered} = ManagedInstances.create(attrs, "other")

    assert {:error, :already_registered} =
             ManagedInstances.create(%{attrs | "node_id" => Ecto.UUID.generate()}, "owner")
  end

  test "existing domain and port cannot be reserved by a second franchise" do
    node = ready_node("pilot")
    first = Ecto.UUID.generate()
    second = Ecto.UUID.generate()

    attrs = %{
      "node_id" => node.id,
      "name" => "Cafe",
      "short_name" => "cafe",
      "instance_id" => first
    }

    assert {:ok, _, _} = ManagedInstances.create(attrs, "owner")
    assert {:error, _} = ManagedInstances.create(%{attrs | "instance_id" => second}, "owner")
    assert Nodes.placement_for(second) == nil
    assert length(Domains.list_domains()) == 3
  end

  test "DNS gate dispatches the pinned operation and only public HTTPS checks mark it ready" do
    node = ready_node("pilot")
    id = Ecto.UUID.generate()
    attrs = %{"node_id" => node.id, "name" => "Cafe", "short_name" => "cafe", "instance_id" => id}
    {:ok, operation, _} = ManagedInstances.create(attrs, "owner")

    assert :ok = ManagedInstances.advance(operation.id)
    operation = Repo.get!(Operation, operation.id)
    assert operation.status == "pending"
    assert operation.progress["stage"] == "dns_ready"

    args = operation.args

    Req.Test.stub(Bastion.Http, fn conn ->
      binding_id =
        case conn.host do
          "cafe.delivest.ru" -> args["site_binding_id"]
          "api-cafe.delivest.ru" -> args["api_binding_id"]
          "media-cafe.delivest.ru" -> args["media_binding_id"]
        end

      conn
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", binding_id)
      |> Plug.Conn.send_resp(200, "ready")
    end)

    assert {:ok, %{status: "waiting_external", progress: %{"stage" => "verifying"}}} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{
                 "stage" => "ready",
                 "instance_id" => id,
                 "project_name" => Nodes.placement_for(id).project_name,
                 "gateway_port" => args["gateway_port"],
                 "release_version" => "1.25.0"
               }
             })

    assert {:error, :busy} = Nodes.queue(id, "start", "owner", %{})

    assert {:ok, %{status: "waiting_external", progress: %{"stage" => "verifying"}}} =
             Nodes.update_operation(node.id, operation.id, "command_result", %{
               "status" => "ok",
               "result" => %{"stage" => "ready"}
             })

    assert %{success: success, failure: 0} = Oban.drain_queue(queue: :default)
    assert success >= 1
    assert Repo.get!(Operation, operation.id).status == "ok"
    assert Repo.get!(Operation, operation.id).progress["finalized"] == true
    assert Enum.all?(ManagedInstances.bindings(id), &(&1.state == "connected"))

    assert :ok =
             Bastion.ManagedInstances.FinalizeWorker.perform(%Oban.Job{
               args: %{"operation_id" => operation.id}
             })

    assert Repo.get!(Operation, operation.id).status == "ok"
    assert Enum.all?(ManagedInstances.bindings(id), &(&1.state == "connected"))
    assert Repo.get!(Operation, operation.id).status == "ok"
  end

  test "creation publishes all three addresses before waiting for public DNS" do
    Application.put_env(:bastion, :test_dns_pid, self())
    Application.put_env(:bastion, :test_domain_addresses, {:ok, []})
    node = ready_node("publish-before-wait")
    id = Ecto.UUID.generate()
    attrs = %{"node_id" => node.id, "name" => "Cafe", "short_name" => "cafe", "instance_id" => id}
    assert {:ok, operation, _} = ManagedInstances.create(attrs, "owner")

    assert :waiting_dns = ManagedInstances.advance(operation.id)
    assert_receive {:dns_zone_checked, "delivest.ru"}
    assert_receive {:dns_add, {"delivest.ru", "cafe", "A", "8.8.8.8"}}
    assert_receive {:dns_add, {"delivest.ru", "api-cafe", "A", "8.8.8.8"}}
    assert_receive {:dns_add, {"delivest.ru", "media-cafe", "A", "8.8.8.8"}}
    assert_receive {:dns_lookup, "cafe.delivest.ru"}
    assert Repo.get!(Operation, operation.id).progress["stage"] == "waiting_dns"
  end

  test "creation publishes every A and AAAA record before DNS propagation checks" do
    Application.put_env(:bastion, :test_dns_pid, self())
    ipv6 = "2001:4860:4860::8888"
    Application.put_env(:bastion, :test_domain_addresses, {:ok, ["8.8.8.8", ipv6]})
    node = ready_node("dual-stack")

    assert {:ok, _} =
             Nodes.update_public_addresses(node, %{
               "public_ipv4" => "8.8.8.8",
               "public_ipv6" => ipv6
             })

    id = Ecto.UUID.generate()
    attrs = %{"node_id" => node.id, "name" => "Cafe", "short_name" => "cafe", "instance_id" => id}
    assert {:ok, operation, _} = ManagedInstances.create(attrs, "owner")

    assert :ok = ManagedInstances.advance(operation.id)
    assert_receive {:dns_zone_checked, "delivest.ru"}

    for subdomain <- ["cafe", "api-cafe", "media-cafe"] do
      assert_receive {:dns_add, {"delivest.ru", ^subdomain, "A", "8.8.8.8"}}
      assert_receive {:dns_add, {"delivest.ru", ^subdomain, "AAAA", ^ipv6}}
    end

    assert_receive {:dns_authoritative_lookup, "cafe.delivest.ru"}
  end

  test "partial DNS publication retries on the same operation before any lookup" do
    Application.put_env(:bastion, :test_dns_pid, self())
    Application.put_env(:bastion, :test_dns_fail_add, {"delivest.ru", "api-cafe", "A", "8.8.8.8"})

    node = ready_node("partial-publication")
    id = Ecto.UUID.generate()
    attrs = %{"node_id" => node.id, "name" => "Cafe", "short_name" => "cafe", "instance_id" => id}
    assert {:ok, operation, _} = ManagedInstances.create(attrs, "owner")

    assert {:error, :provider_unavailable} = ManagedInstances.advance(operation.id)
    assert_receive {:dns_zone_checked, "delivest.ru"}
    assert_receive {:dns_add, {"delivest.ru", "cafe", "A", "8.8.8.8"}}
    assert_receive {:dns_add, {"delivest.ru", "api-cafe", "A", "8.8.8.8"}}
    refute_receive {:dns_lookup, _}
    assert Repo.get!(Operation, operation.id).progress["stage"] == "dns_error"

    Application.delete_env(:bastion, :test_dns_fail_add)
    assert :ok = ManagedInstances.advance(operation.id)
    refute_receive {:dns_zone_checked, _}
    assert Repo.get!(Operation, operation.id).status == "pending"
    assert length(ManagedInstances.bindings(id)) == 3
  end

  test "correct existing record is preserved after confirming zone write access" do
    Application.put_env(:bastion, :test_dns_pid, self())

    Application.put_env(:bastion, :test_dns_existing, [
      {"delivest.ru", "cafe", "A", "8.8.8.8"}
    ])

    node = ready_node("existing-record")
    id = Ecto.UUID.generate()
    attrs = %{"node_id" => node.id, "name" => "Cafe", "short_name" => "cafe", "instance_id" => id}
    assert {:ok, operation, _} = ManagedInstances.create(attrs, "owner")
    assert :ok = ManagedInstances.advance(operation.id)
    assert_receive {:dns_zone_checked, "delivest.ru"}

    site = Enum.find(ManagedInstances.bindings(id), &(&1.purpose == "site"))
    assert site.owned_records == %{}
  end

  test "authoritative and public DNS observations report different pending causes" do
    Application.put_env(:bastion, :test_authoritative_addresses, {:ok, ["8.8.8.8"]})
    Application.put_env(:bastion, :test_domain_addresses, {:ok, []})

    assert {:error,
            {:dns_mismatch,
             %{"reason" => "resolver_pending", "authoritative" => ["8.8.8.8"], "public" => []}}} =
             Domains.PublicDNS.check_for_create("cafe.delivest.ru", "delivest.ru", ["8.8.8.8"])

    Application.put_env(:bastion, :test_authoritative_addresses, {:ok, ["1.1.1.1"]})
    Application.put_env(:bastion, :test_domain_addresses, {:ok, ["8.8.8.8"]})

    assert {:error,
            {:dns_mismatch,
             %{
               "reason" => "authoritative_mismatch",
               "authoritative" => ["1.1.1.1"],
               "public" => ["8.8.8.8"]
             }}} =
             Domains.PublicDNS.check_for_create("cafe.delivest.ru", "delivest.ru", ["8.8.8.8"])

    Application.put_env(:bastion, :test_authoritative_addresses, {:ok, ["8.8.8.8"]})
    Application.put_env(:bastion, :test_public_dns_status, {:error, :nxdomain})

    assert {:error,
            {:dns_mismatch, %{"reason" => "public_negative_cache", "public_status" => "nxdomain"}}} =
             Domains.PublicDNS.check_for_create("cafe.delivest.ru", "delivest.ru", ["8.8.8.8"])

    Application.put_env(:bastion, :test_authoritative_addresses, {:error, :timeout})
    Application.put_env(:bastion, :test_public_dns_status, {:ok, ["8.8.8.8"]})

    assert {:error,
            {:dns_mismatch,
             %{
               "reason" => "authoritative_timeout",
               "authoritative_status" => "timeout",
               "public" => ["8.8.8.8"]
             }}} =
             Domains.PublicDNS.check_for_create("cafe.delivest.ru", "delivest.ru", ["8.8.8.8"])

    Application.put_env(
      :bastion,
      :test_authoritative_addresses,
      {:error, :authoritative_nameserver_missing}
    )

    assert {:error, {:dns_mismatch, %{"reason" => "authoritative_lookup_failed"}}} =
             Domains.PublicDNS.check_for_create("cafe.delivest.ru", "delivest.ru", ["8.8.8.8"])
  end

  test "prepared site requires recorded browser confirmation before one action activation" do
    {node, id, args} = created_instance()
    new_binding = prepared_site(id)

    assert {:error, :not_verified} = ManagedInstances.activate(new_binding.id, "owner")
    assert {:ok, _} = ManagedInstances.confirm_browser(new_binding.id, "owner")
    assert {:ok, activation} = ManagedInstances.activate(new_binding.id, "owner")

    assert activation.args["verification_id"] ==
             Repo.get!(Domains.Binding, new_binding.id).observed_records["browser_verification"][
               "id"
             ]

    Req.Test.stub(Bastion.Http, fn conn ->
      if conn.host == "cafe.delivest.ru" do
        conn
        |> Plug.Conn.put_resp_header(
          "location",
          "https://new.example.org" <> conn.request_path <> "?check=1"
        )
        |> Plug.Conn.send_resp(308, "")
      else
        binding_id =
          case conn.host do
            "new.example.org" -> new_binding.id
            "api-cafe.delivest.ru" -> args["api_binding_id"]
            "media-cafe.delivest.ru" -> args["media_binding_id"]
          end

        conn
        |> Plug.Conn.put_resp_header("x-delivest-binding-id", binding_id)
        |> Plug.Conn.send_resp(200, "ok")
      end
    end)

    assert {:ok, _} =
             Nodes.update_operation(node.id, activation.id, "command_result", %{
               "status" => "ok",
               "result" => %{
                 "activated" => true,
                 "hostname" => "new.example.org",
                 "binding_id" => new_binding.id,
                 "previous_hostname" => "cafe.delivest.ru",
                 "previous_binding_id" => args["site_binding_id"]
               }
             })

    assert Repo.get!(Operation, activation.id).status == "waiting_external"
    assert {:error, :busy} = Nodes.queue(id, "stop", "owner", %{})

    assert %{success: success, failure: 0} = Oban.drain_queue(queue: :default)
    assert success >= 1
    assert Repo.get!(Domains.Binding, new_binding.id).primary
    refute Repo.get!(Domains.Binding, args["site_binding_id"]).primary
    assert Repo.get!(Bastion.Instances.Instance, id).hosts["site"] == "new.example.org"

    assert :ok =
             Bastion.ManagedInstances.FinalizeWorker.perform(%Oban.Job{
               args: %{"operation_id" => activation.id}
             })

    assert Repo.get!(Operation, activation.id).status == "ok"
    assert Repo.get!(Domains.Binding, new_binding.id).primary
  end

  test "failed external redirect check keeps old primary and queues rollback with same verification" do
    {node, id, args} = created_instance()
    new_binding = prepared_site(id)
    {:ok, _} = ManagedInstances.confirm_browser(new_binding.id, "owner")
    {:ok, activation} = ManagedInstances.activate(new_binding.id, "owner")

    Req.Test.stub(Bastion.Http, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", new_binding.id)
      |> Plug.Conn.send_resp(200, "no redirect")
    end)

    {:ok, _} =
      Nodes.update_operation(node.id, activation.id, "command_result", %{
        "status" => "ok",
        "result" => %{
          "activated" => true,
          "hostname" => "new.example.org",
          "binding_id" => new_binding.id,
          "previous_hostname" => "cafe.delivest.ru",
          "previous_binding_id" => args["site_binding_id"]
        }
      })

    assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :default)
    assert Repo.get!(Domains.Binding, args["site_binding_id"]).primary
    refute Repo.get!(Domains.Binding, new_binding.id).primary
    assert Repo.get!(Bastion.Instances.Instance, id).hosts["site"] == "cafe.delivest.ru"
    assert [rollback, _activation | _] = Nodes.operations_for(id)
    assert rollback.action == "domain_rollback"
    assert rollback.args == activation.args
    assert rollback.status == "pending"
    assert Repo.get!(Operation, activation.id).progress["rollback_operation_id"] == rollback.id

    rollback |> Ecto.Changeset.change(status: "unknown") |> Repo.update!()
    assert {:ok, %Operation{id: same_id}} = ManagedInstances.retry_rollback(id, "owner")
    assert same_id == rollback.id
    rollback |> Ecto.Changeset.change(status: "error") |> Repo.update!()
    assert {:error, :not_verified} = ManagedInstances.activate(new_binding.id, "owner")
    assert {:ok, retry} = ManagedInstances.retry_rollback(id, "owner")
    refute retry.id == rollback.id
    assert retry.args == rollback.args
    assert {:error, :busy} = Nodes.queue(id, "stop", "owner", %{})

    Req.Test.stub(Bastion.Http, fn conn ->
      binding_id =
        case conn.host do
          "cafe.delivest.ru" -> args["site_binding_id"]
          "api-cafe.delivest.ru" -> args["api_binding_id"]
          "media-cafe.delivest.ru" -> args["media_binding_id"]
        end

      conn
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", binding_id)
      |> Plug.Conn.send_resp(200, "ok")
    end)

    assert {:ok, %{status: "waiting_external"}} =
             Nodes.update_operation(node.id, retry.id, "command_result", %{
               "status" => "ok",
               "result" => %{
                 "restored" => true,
                 "previous_binding_id" => args["site_binding_id"]
               }
             })

    assert {:error, :busy} = Nodes.queue(id, "stop", "owner", %{})
    assert %{success: success, failure: 0} = Oban.drain_queue(queue: :default)
    assert success >= 1
    assert Repo.get!(Operation, retry.id).status == "ok"
    assert Repo.get!(Operation, retry.id).progress["finalized"] == true

    assert :ok =
             Bastion.ManagedInstances.FinalizeWorker.perform(%Oban.Job{
               args: %{"operation_id" => retry.id}
             })

    assert Repo.get!(Domains.Binding, args["site_binding_id"]).primary
    assert {:ok, next_activation} = ManagedInstances.activate(new_binding.id, "owner")
    assert next_activation.action == "domain_activate"
  end

  test "activation failure and rollback reservation commit together" do
    {node, id, args} = created_instance()
    new_binding = prepared_site(id)
    {:ok, _} = ManagedInstances.confirm_browser(new_binding.id, "owner")
    {:ok, activation} = ManagedInstances.activate(new_binding.id, "owner")

    {:ok, _} =
      Nodes.update_operation(node.id, activation.id, "command_result", %{
        "status" => "ok",
        "result" => %{"activated" => false}
      })

    Repo.get!(Operation, activation.id)
    |> Ecto.Changeset.change(args: Map.delete(activation.args, "verification_id"))
    |> Repo.update!()

    assert {:error, {:rollback_queue_failed, :invalid_action_or_args}} =
             Bastion.ManagedInstances.FinalizeWorker.perform(%Oban.Job{
               args: %{"operation_id" => activation.id}
             })

    assert Repo.get!(Operation, activation.id).status == "waiting_external"
    assert Repo.get!(Domains.Binding, args["site_binding_id"]).primary
    refute Enum.any?(Nodes.operations_for(id), &(&1.action == "domain_rollback"))
    assert {:error, :busy} = Nodes.queue(id, "stop", "owner", %{})
  end

  defp created_instance do
    node = ready_node("pilot")
    id = Ecto.UUID.generate()

    {:ok, operation, _} =
      ManagedInstances.create(
        %{
          "node_id" => node.id,
          "name" => "Cafe",
          "short_name" => "cafe",
          "instance_id" => id
        },
        "owner"
      )

    :ok = ManagedInstances.advance(operation.id)
    args = operation.args

    Req.Test.stub(Bastion.Http, fn conn ->
      binding_id =
        case conn.host do
          "cafe.delivest.ru" -> args["site_binding_id"]
          "api-cafe.delivest.ru" -> args["api_binding_id"]
          "media-cafe.delivest.ru" -> args["media_binding_id"]
        end

      conn
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", binding_id)
      |> Plug.Conn.send_resp(200, "ok")
    end)

    {:ok, _} =
      Nodes.update_operation(node.id, operation.id, "command_result", %{
        "status" => "ok",
        "result" => %{
          "stage" => "ready",
          "instance_id" => id,
          "project_name" => Nodes.placement_for(id).project_name,
          "gateway_port" => args["gateway_port"],
          "release_version" => "1.25.0"
        }
      })

    %{success: _, failure: 0} = Oban.drain_queue(queue: :default)
    {node, id, args}
  end

  defp prepared_site(id) do
    {:ok, domain} =
      Domains.create_domain(%{"hostname" => "new.example.org", "dns_mode" => "external"})

    {:ok, {binding, proof}} = Domains.reserve_with_proof(domain.id, id, "site", false)
    Application.put_env(:bastion, :test_domain_txt, {:ok, [proof]})
    {:ok, prepare} = Domains.request_prepare(binding.id, nil, "owner")

    Req.Test.stub(Bastion.Http, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("x-delivest-binding-id", binding.id)
      |> Plug.Conn.send_resp(200, "ok")
    end)

    {:ok, _} =
      Nodes.update_operation(prepare.node_id, prepare.id, "command_result", %{
        "status" => "ok",
        "result" => %{
          "verified" => true,
          "binding_id" => binding.id,
          "hostname" => domain.hostname,
          "certificate_expires_at" => "2027-01-01T00:00:00Z"
        }
      })

    %{success: 1, failure: 0} = Oban.drain_queue(queue: :default)
    Repo.get!(Domains.Binding, binding.id)
  end

  defp ready_node(name) do
    {:ok, node, token} = Nodes.create_node(name)
    {:ok, _, _} = Nodes.register(token, 1)
    {:ok, _} = Nodes.update_public_addresses(node, %{"public_ipv4" => "8.8.8.8"})

    :ok =
      Nodes.record_heartbeat(node.id, %{
        "sample_id" => Ecto.UUID.generate(),
        "sampled_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "version" => "0.1.0",
        "metrics" => %{},
        "instances" => [],
        "infrastructure" => %{"ready" => true}
      })

    Repo.get!(Nodes.Node, node.id)
  end
end
