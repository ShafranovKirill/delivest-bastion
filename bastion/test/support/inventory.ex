defmodule Bastion.Inventory do
  alias Bastion.{Nodes, Instances, Repo, Landing.Lead}

  def fleet do
    [a, b] =
      for name <- ~w(N1 N2) do
        {:ok, n, t} = Nodes.create_node(name)
        {:ok, _, _} = Nodes.register(t, 1)

        :ok =
          Nodes.record_heartbeat(n.id, %{
            "sample_id" => name,
            "sampled_at" => DateTime.to_iso8601(DateTime.utc_now()),
            "version" => "0.4.1",
            "instances" => [],
            "metrics" => %{},
            "infrastructure" => %{"ready" => true}
          })

        Nodes.get_node(n.id)
      end

    managed =
      for {n, p, i} <- [{a, "north", 1}, {a, "center", 2}, {b, "south", 3}] do
        id = Ecto.UUID.generate()
        hosts = %{"api" => "api.#{p}.test", "site" => "#{p}.test"}
        {:ok, _} = Nodes.prepare_instance(n.id, id, p, hosts, p, 18080 + i)

        Instances.get_instance(id)
        |> Ecto.Changeset.change(desired_state: "running")
        |> Repo.update!()
      end

    {[a, b], managed, Bastion.Fixtures.instance_fixture()}
  end

  def leads(now \\ DateTime.utc_now(:second)) do
    for i <- 1..205 do
      at = DateTime.add(now, -i * 1800)

      attrs =
        Enum.at(
          [
            %{},
            %{"utm_source" => "vk"},
            %{"utm_source" => "telegram"},
            %{
              "utm_medium" => "referral",
              "utm_campaign" => "South",
              "utm_content" => "delivest_footer",
              "utm_source" => "south.test"
            }
          ],
          rem(i, 4)
        )

      Repo.insert!(%Lead{
        request_id: "inventory-#{i}",
        session_id: "visit-#{i}",
        contact: "demo#{i}@example.test",
        name: "Тест #{i}",
        attribution: attrs,
        inserted_at: at,
        updated_at: at
      })
    end
  end
end
