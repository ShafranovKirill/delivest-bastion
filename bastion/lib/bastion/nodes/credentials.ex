defmodule Bastion.Nodes.Credentials do
  import Ecto.Query
  alias Bastion.Nodes.Node
  alias Bastion.Repo

  def ready?(%Node{} = node) do
    is_nil(node.credential_revoked_at) and not is_nil(node.credential_hash) and
      not is_nil(node.last_seen_at) and
      DateTime.diff(DateTime.utc_now(), node.last_seen_at) < 90 and
      node.infrastructure["ready"] == true
  end

  def create_node(name) when is_binary(name) do
    token = secret()

    result =
      %Node{}
      |> Node.changeset(%{name: name})
      |> Ecto.Changeset.put_change(:registration_token_hash, hash(token))
      |> Repo.insert()

    case result do
      {:ok, node} ->
        Bastion.Nodes.Events.broadcast()
        {:ok, node, token}

      error ->
        error
    end
  end

  def reset_registration(%Node{} = node) do
    token = secret()

    case node |> Ecto.Changeset.change(registration_token_hash: hash(token)) |> Repo.update() do
      {:ok, updated} -> {:ok, updated, token}
      error -> error
    end
  end

  def register(token, 1) when is_binary(token) do
    credential = secret()

    result =
      Repo.transaction(fn ->
        node =
          Repo.one(
            from n in Node, where: n.registration_token_hash == ^hash(token), lock: "FOR UPDATE"
          )

        if node do
          node
          |> Ecto.Changeset.change(
            registration_token_hash: nil,
            credential_hash: hash(credential),
            registered_at: DateTime.utc_now(),
            probe_session: nil,
            ping_supported: false,
            credential_revoked_at: nil,
            credential_revision: node.credential_revision + 1
          )
          |> Repo.update!()
        else
          Repo.rollback(:invalid_token)
        end
      end)

    case result do
      {:ok, node} ->
        Bastion.Nodes.Events.broadcast()
        {:ok, node, credential}

      error ->
        error
    end
  end

  def register(_token, _version), do: {:error, :unsupported_protocol}

  def authenticate(node_id, credential) when is_binary(node_id) and is_binary(credential) do
    with {:ok, id} <- Ecto.UUID.cast(node_id),
         %Node{} = node <- Repo.get(Node, id),
         true <- is_binary(node.credential_hash) and is_nil(node.credential_revoked_at),
         true <- Plug.Crypto.secure_compare(node.credential_hash, hash(credential)) do
      {:ok, node}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authenticate(_, _), do: {:error, :unauthorized}

  def authenticate_credential(credential) when is_binary(credential) do
    digest = hash(credential)

    case Repo.one(
           from n in Node, where: n.credential_hash == ^digest and is_nil(n.credential_revoked_at)
         ) do
      %Node{} = node -> {:ok, node}
      _ -> {:error, :unauthorized}
    end
  end

  def authenticate_credential(_), do: {:error, :unauthorized}

  def credential_active?(node_id, revision) do
    Repo.exists?(
      from n in Node,
        where:
          n.id == ^node_id and n.credential_revision == ^revision and
            is_nil(n.credential_revoked_at) and not is_nil(n.credential_hash)
    )
  end

  def revoke(%Node{} = node) do
    node
    |> Ecto.Changeset.change(credential_hash: nil, credential_revoked_at: DateTime.utc_now())
    |> Repo.update()
    |> case do
      {:ok, updated} ->
        BastionWeb.Endpoint.broadcast("node:#{node.id}", "disconnect", %{})
        Bastion.Nodes.Events.broadcast()
        {:ok, updated}

      error ->
        error
    end
  end

  def secret, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  def hash(value), do: :crypto.hash(:sha256, value)
end
