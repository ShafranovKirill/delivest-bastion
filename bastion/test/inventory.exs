defmodule Bastion.InventoryTest do
  use Bastion.DataCase, async: false
  alias Bastion.{Inventory, Instances, Landing, Checks.Minute, Checks.Probe}

  test "minute fanout" do
    {nodes, managed, agent} = Inventory.fleet()
    assert length(nodes) == 2 and length(managed) == 3 and agent.transport != "node"
    assert map_size(Bastion.Nodes.active_placements()) == 3
    owner = self()

    for {delay, index} <- Enum.with_index([0, 100, 0, 100, 0, 100]) do
      Req.Test.stub(Bastion.Http, fn c ->
        send(owner, {:hit, c.host, c.request_path})
        if c.host == "north.test", do: Process.sleep(delay)

        if c.request_path == "/ready",
          do: Req.Test.json(c, %{"status" => "ok"}),
          else: Plug.Conn.send_resp(c, 200, ~s(<div id="app"></div>))
      end)

      {us, :ok} =
        :timer.tc(fn ->
          now = DateTime.add(DateTime.utc_now(), index * 60)

          Minute.plan(now)
          |> Task.async_stream(fn c -> Probe.run(c.id, fn -> now end) end)
          |> Enum.each(fn {:ok, :ok} -> :ok end)
        end)

      hits =
        for _ <- 1..8 do
          assert_received {:hit, h, p}
          {h, p}
        end

      assert length(Enum.uniq(hits)) == 8
      assert Enum.count(Instances.list_instances(), & &1.checked_at) == 4
      IO.inspect({delay, us}, label: "delay_ms, cycle_us")
    end

    rows = Inventory.leads()
    assert Repo.aggregate(Landing.Lead, :count) == 205
    assert Repo.aggregate(Landing.Leads.query(%{}, "", "asc"), :count) == 205
    assert Landing.get_lead(to_string(List.last(rows).id)) == List.last(rows)
  end
end
