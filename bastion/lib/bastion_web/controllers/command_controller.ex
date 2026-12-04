defmodule BastionWeb.CommandController do
  use BastionWeb, :controller
  import Ecto.Query

  alias Bastion.Domains.Domain
  alias Bastion.Instances.Instance
  alias Bastion.Nodes.Node
  alias Bastion.Repo
  alias BastionWeb.Shell

  def search(conn, params) do
    term =
      case params do
        %{"q" => q} when is_binary(q) -> q |> String.trim() |> String.slice(0, 120)
        _ -> ""
      end

    query = String.downcase(term)

    sections =
      for item <- Shell.navigation(), String.contains?(String.downcase(item.label), query) do
        %{label: item.label, path: item.path, group: "Разделы"}
      end

    records =
      if String.length(query) >= 2 do
        franchises =
          for {id, name} <- matches(Instance, :name, query, :hosts) do
            %{label: name, path: ~p"/instances/#{id}", group: "Франшизы"}
          end

        nodes =
          for {id, name} <- matches(Node, :name, query) do
            %{label: name, path: ~p"/nodes/#{id}", group: "Серверы"}
          end

        domains =
          for {id, hostname} <- matches(Domain, :hostname, query) do
            %{label: hostname, path: ~p"/domains/#{id}", group: "Домены"}
          end

        franchises ++ nodes ++ domains
      else
        []
      end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(%{results: sections ++ records})
  end

  defp matches(schema, column, query, hosts \\ nil) do
    rows =
      from row in schema,
        where: fragment("strpos(lower(?), ?) > 0", field(row, ^column), ^query),
        order_by: [asc: field(row, ^column), asc: row.id],
        limit: 6,
        select: {row.id, field(row, ^column)}

    rows =
      if hosts do
        from row in rows,
          or_where:
            fragment(
              "strpos(lower(COALESCE((?)->>'site', '')), ?) > 0 OR strpos(lower(COALESCE((?)->>'api', '')), ?) > 0",
              field(row, ^hosts),
              ^query,
              field(row, ^hosts),
              ^query
            )
      else
        rows
      end

    Repo.all(rows)
  end
end
