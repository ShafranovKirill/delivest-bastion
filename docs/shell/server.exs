:test = Mix.env()
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Bastion.Repo, ownership_timeout: 600_000)
Ecto.Adapters.SQL.Sandbox.mode(Bastion.Repo, {:shared, self()})

if System.get_env("RELEASE_MATRIX") == "1" do
  Code.require_file("../release/fixtures.exs", __DIR__)
else
  Bastion.Inventory.fleet()
end

Application.put_env(:bastion, :telegram_bot_token, "mock")
Application.put_env(:bastion, :telegram_chat_id, "42")
Req.Test.set_req_test_to_shared()

Req.Test.stub(Bastion.Http, fn conn ->
  {:ok, body, conn} = Plug.Conn.read_body(conn)
  %{"text" => "<code>" <> <<digits::binary-size(6), "</code>">>} = Jason.decode!(body)
  File.write!(System.fetch_env!("PROBE_CODE"), digits)
  Req.Test.json(conn, %{"ok" => true, "result" => %{}})
end)

{:ok, _} = Bandit.start_link(plug: BastionWeb.Endpoint, ip: {127, 0, 0, 1}, port: 49126)
Process.sleep(540_000)
