alias Bastion.{Repo, Monitoring, Landing.Link}
{[n | _], [i, other | _], agent} = Bastion.Inventory.fleet()
[lead | _] = Bastion.Inventory.leads()
{:ok, d} = Bastion.Domains.create_domain(%{hostname: "manual.example.org", dns_mode: "manual"})
{:ok, op} = Bastion.Nodes.queue(other.id, "stop", "admin")

Repo.transaction(fn ->
  Monitoring.warning("scheduler", "Bastion", "Пропущен цикл", DateTime.utc_now())
end)

link =
  Link.draft()
  |> Link.change(%{
    "name" => String.duplicate("Тест", 36),
    "utm_source" => "telegram",
    "utm_campaign" => "январь",
    "utm_medium" => "partner"
  })
  |> Repo.insert!()

File.write!(
  System.fetch_env!("PROBE_CODE") <> ".json",
  Jason.encode!(%{
    "/instances" => i.id,
    "/instances/:id/logs" => agent.id,
    "/nodes" => n.id,
    "/domains" => d.id,
    "/operations" => op.id,
    "/monitoring/incidents" => Repo.one!(Monitoring.Incident).id,
    "/landing/links" => link.id,
    "/leads" => lead.id
  })
)
