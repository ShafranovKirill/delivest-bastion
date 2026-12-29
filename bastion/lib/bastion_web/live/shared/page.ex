defmodule BastionWeb.Shared.Page do
  @moduledoc "Server paging for the in-memory fleet snapshots."

  def params(params) do
    size = parse(params["size"], 20)

    %{
      q: if(is_binary(params["q"]), do: params["q"], else: ""),
      size: if(size in [20, 50, 100], do: size, else: 20),
      page: parse(params["page"], 1),
      sort: if(params["sort"] == "desc", do: "desc", else: "asc")
    }
  end

  defp parse(s, fallback) when is_binary(s) and byte_size(s) <= 9 do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> fallback
    end
  end

  defp parse(_, fallback), do: fallback

  def select(rows, params, key) do
    query = String.downcase(String.trim(params.q))

    sorted =
      rows
      |> Enum.map(fn row ->
        {name, id} = key.(row)
        {{String.downcase(name), id}, row}
      end)
      |> Enum.filter(fn {{name, _}, _} -> String.contains?(name, query) end)
      |> Enum.sort_by(&elem(&1, 0), if(params.sort == "desc", do: :desc, else: :asc))

    total = length(sorted)
    pages = max(1, ceil(total / params.size))
    page = min(params.page, pages)
    items = sorted |> Enum.slice((page - 1) * params.size, params.size) |> Enum.map(&elem(&1, 1))
    Map.merge(params, %{page: page, pages: pages, total: total, items: items})
  end

  def change(base, current, "resize", attrs),
    do: path(base, %{current | size: params(attrs).size}, 1)

  def change(base, current, "filter", attrs),
    do: path(base, %{params(attrs) | size: current.size}, 1)

  def query(query, params) do
    import Ecto.Query
    total = Bastion.Repo.aggregate(query, :count)
    pages = max(1, ceil(total / params.size))
    page = min(params.page, pages)

    items =
      Bastion.Repo.all(from r in query, limit: ^params.size, offset: ^((page - 1) * params.size))

    Map.merge(params, %{page: page, pages: pages, total: total, items: items})
  end

  def path(base, params, page) do
    base <>
      if(String.contains?(base, "?"), do: "&", else: "?") <>
      URI.encode_query(%{q: params.q, size: params.size, sort: params.sort, page: page})
  end
end
