defmodule Bastion.Releases.Managed do
  @moduledoc "Resolve the deployment package of the latest published stable release."

  @api "https://api.github.com/repos/ShafranovKirill/delivest"
  @digest ~r/\Asha256:([0-9a-f]{64})\z/
  @version ~r/\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z/
  @sha ~r/\A[0-9a-f]{64}\z/

  @max_package_bytes 1_048_576
  @max_upgrade_steps 12

  def latest, do: release("#{@api}/releases/latest")

  def stable_version?(version), do: is_binary(version) and Regex.match?(@version, version)

  def valid_package?(version, url, sha) do
    stable_version?(version) and
      url ==
        "https://github.com/ShafranovKirill/delivest/releases/download/v#{version}/delivest-deploy-#{version}.tar.gz" and
      is_binary(sha) and Regex.match?(@sha, sha)
  end

  def catalog do
    with {:ok, release} <- latest() do
      case verify_upgrade(release) do
        {:ok, verified} -> {:ok, verified}
        {:error, _} -> {:ok, Map.put(release, :base_version, nil)}
      end
    end
  end

  def verify_upgrade(release) do
    case upgrade_policy(release) do
      {:ok, %{base: base, compatible?: true}} -> {:ok, Map.put(release, :base_version, base)}
      _ -> {:error, :no_upgrade_path}
    end
  end

  def latest_upgrade do
    case catalog() do
      {:ok, %{base_version: nil}} -> {:error, :no_upgrade_path}
      result -> result
    end
  end

  def next(current) when is_binary(current) do
    with true <- stable_version?(current),
         {:ok, release} <- latest() do
      next(release, current, @max_upgrade_steps)
    else
      false -> {:error, :installation_not_ready}
      error -> error
    end
  end

  def next(_), do: {:error, :installation_not_ready}

  defp next(release, current, remaining) do
    cond do
      not Bastion.Releases.newer?(release.version, current) ->
        {:error, :already_current}

      remaining == 0 ->
        {:error, :no_upgrade_path}

      true ->
        with {:ok, %{base: base, compatible?: compatible?}} <- upgrade_policy(release) do
          cond do
            base == current and compatible? ->
              {:ok, Map.put(release, :base_version, base)}

            Bastion.Releases.newer?(base, current) ->
              with {:ok, previous} <- release("#{@api}/releases/tags/v#{base}", base) do
                next(previous, current, remaining - 1)
              end

            true ->
              {:error, :no_upgrade_path}
          end
        end
    end
  end

  defp release(endpoint, expected_version \\ nil) do
    with {:ok, release} <- fetch(endpoint),
         %{"tag_name" => "v" <> version, "draft" => false, "prerelease" => false} <- release,
         true <- is_nil(expected_version) or expected_version == version,
         true <- stable_version?(version) and is_binary(release["published_at"]),
         assets when is_list(assets) <- release["assets"],
         [asset] <- Enum.filter(assets, &package?(&1, version)),
         %{"digest" => digest, "browser_download_url" => url} <- asset,
         [_, sha] <- Regex.run(@digest, digest),
         true <- valid_package?(version, url, sha) do
      {:ok, %{version: version, url: url, sha256: sha}}
    else
      {:error, _} = error -> error
      _ -> {:error, :release_package_unavailable}
    end
  end

  defp upgrade_policy(release) do
    with {:ok, %{status: 200, body: body}} when is_binary(body) <-
           Req.get(
             release.url,
             [
               retry: false,
               receive_timeout: 10_000,
               decode_body: false,
               into: &collect_package/2
             ] ++ Application.get_env(:bastion, :req_options, [])
           ),
         true <- byte_size(body) <= @max_package_bytes,
         true <- Base.encode16(:crypto.hash(:sha256, body), case: :lower) == release.sha256,
         {:ok, [{~c"managed-upgrade.json", json}]} <-
           :erl_tar.extract({:binary, body}, [
             :compressed,
             :memory,
             {:files, [~c"managed-upgrade.json"]}
           ]),
         {:ok, %{"base_version" => base, "compatibility" => compatibility}}
         when is_binary(base) and compatibility in ["compatible", "incompatible"] <-
           Jason.decode(json),
         true <- stable_version?(base) and Bastion.Releases.newer?(release.version, base) do
      {:ok, %{base: base, compatible?: compatibility == "compatible"}}
    else
      _ -> {:error, :no_upgrade_path}
    end
  end

  defp collect_package({:data, chunk}, {request, response}) do
    body = response.body || ""

    if byte_size(body) + byte_size(chunk) <= @max_package_bytes,
      do: {:cont, {request, %{response | body: body <> chunk}}},
      else: {:halt, {request, %{response | status: 413}}}
  end

  defp package?(%{"name" => name}, version),
    do: name == "delivest-deploy-#{version}.tar.gz"

  defp package?(_, _), do: false

  defp fetch(url) do
    case Req.get(
           url,
           [
             headers: [{"accept", "application/vnd.github+json"}],
             retry: false,
             receive_timeout: 10_000
           ] ++
             Application.get_env(:bastion, :req_options, [])
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      _ -> {:error, :release_unavailable}
    end
  end
end
