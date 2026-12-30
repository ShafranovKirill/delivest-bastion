defmodule Bastion.Nodes.Installation do
  import Ecto.Query
  alias Bastion.Nodes.{Credentials, Node, Operation, SshInstaller}
  alias Bastion.Repo
  @ssh_install_timeout_seconds 42 * 60
  @registration_timeout_seconds 10 * 60

  def start_install(name, ssh_attrs) do
    with {:ok, ssh} <- SshInstaller.validate(ssh_attrs) do
      case Repo.get_by(Node, ssh_host: ssh.host, ssh_port: ssh.port) do
        %Node{} = existing ->
          retry_install(existing, ssh_attrs)

        nil ->
          token = Credentials.secret()

          changeset =
            %Node{}
            |> Node.changeset(%{
              name: name,
              ssh_host: ssh.host,
              ssh_port: ssh.port,
              ssh_login: ssh.login,
              ssh_fingerprint: ssh.fingerprint
            })
            |> Ecto.Changeset.put_change(:registration_token_hash, Credentials.hash(token))

          with {:ok, node} <- Repo.insert(changeset),
               {:ok, {operation, token}} <- new_install_attempt(node, ssh, token),
               {:ok, _pid} <-
                 Task.Supervisor.start_child(Bastion.TaskSupervisor, fn ->
                   run_install(node, operation, token, ssh_attrs)
                 end) do
            Bastion.Nodes.Events.broadcast()
            {:ok, node, operation}
          end
      end
    end
  end

  def retry_install(%Node{} = node, ssh_attrs) do
    with {:ok, ssh} <- SshInstaller.validate(ssh_attrs),
         true <-
           node.ssh_host == ssh.host and node.ssh_port == ssh.port and
             node.ssh_login == ssh.login and node.ssh_fingerprint == ssh.fingerprint,
         {:ok, {operation, token}} <- new_install_attempt(node, ssh, nil),
         {:ok, _pid} <-
           Task.Supervisor.start_child(Bastion.TaskSupervisor, fn ->
             run_install(node, operation, token, ssh_attrs)
           end) do
      {:ok, Repo.get(Node, node.id), operation}
    else
      false -> {:error, :ssh_identity_changed}
      error -> error
    end
  end

  defp new_install_attempt(node, ssh, supplied_token) do
    Repo.transaction(fn ->
      locked = Repo.one!(from n in Node, where: n.id == ^node.id, lock: "FOR UPDATE")

      active =
        Repo.one(
          from o in Operation,
            where:
              o.node_id == ^node.id and o.action == "provision_node" and
                o.status in ["pending", "running", "waiting_external"],
            limit: 1,
            lock: "FOR UPDATE"
        )

      if active, do: Repo.rollback(:install_in_progress)
      if Bastion.Fleet.connected?(locked), do: Repo.rollback(:node_connected)
      token = supplied_token || Credentials.secret()

      operation =
        %Operation{node_id: node.id}
        |> Operation.changeset(%{
          action: "provision_node",
          status: "running",
          args: %{},
          requested_by: "admin"
        })
        |> Repo.insert!()

      locked
      |> Ecto.Changeset.change(
        ssh_host: ssh.host,
        ssh_port: ssh.port,
        ssh_login: ssh.login,
        ssh_fingerprint: ssh.fingerprint,
        registration_token_hash: Credentials.hash(token),
        install_status: "checking_ssh",
        install_error: nil,
        install_progress: %{"stage" => "checking_ssh", "operation_id" => operation.id}
      )
      |> Repo.update!()

      {operation, token}
    end)
  end

  defp run_install(node, operation, token, attrs) do
    result =
      try do
        SshInstaller.install(node, token, Map.put(attrs, "operation_id", operation.id))
      rescue
        _ -> {:error, :installer_crashed}
      catch
        _, _ -> {:error, :installer_crashed}
      end

    Repo.transaction(fn ->
      current = Repo.one!(from n in Node, where: n.id == ^node.id, lock: "FOR UPDATE")
      attempt = Repo.one!(from o in Operation, where: o.id == ^operation.id, lock: "FOR UPDATE")

      if current.install_progress["operation_id"] == operation.id and
           attempt.status == "running" do
        attempt_ready =
          current.infrastructure["ready"] == true and not is_nil(current.credential_hash) and
            is_nil(current.registration_token_hash)

        status =
          cond do
            attempt_ready -> "ready"
            result != :ok -> "error"
            true -> "waiting_registration"
          end

        error = if result == :ok or attempt_ready, do: nil, else: inspect(result)

        current
        |> Ecto.Changeset.change(
          install_status: status,
          install_error: error,
          install_progress: %{"stage" => status, "operation_id" => operation.id}
        )
        |> Repo.update!()

        attempt
        |> Ecto.Changeset.change(
          status:
            if(attempt_ready,
              do: "ok",
              else: if(result != :ok, do: "error", else: "waiting_external")
            ),
          progress: %{"stage" => status},
          result:
            if(attempt_ready,
              do: %{"ready" => true},
              else: if(result != :ok, do: %{"reason" => error}, else: %{})
            ),
          finished_at: if(result == :ok and not attempt_ready, do: nil, else: DateTime.utc_now())
        )
        |> Repo.update!()
      end
    end)

    Bastion.Nodes.Events.broadcast()
  end

  def expire_stalled_installs do
    now = DateTime.utc_now()

    changed? =
      Repo.all(
        from o in Operation,
          where: o.action == "provision_node" and o.status in ["running", "waiting_external"]
      )
      |> Enum.reduce(false, fn operation, changed? ->
        if install_expired?(operation, now) do
          {:ok, expired?} =
            Repo.transaction(fn ->
              node =
                Repo.one!(from n in Node, where: n.id == ^operation.node_id, lock: "FOR UPDATE")

              current =
                Repo.one!(from o in Operation, where: o.id == ^operation.id, lock: "FOR UPDATE")

              if current.status in ["running", "waiting_external"] and
                   node.install_progress["operation_id"] == current.id and
                   install_expired?(current, now) do
                if Credentials.ready?(node) and is_nil(node.registration_token_hash) do
                  current
                  |> Ecto.Changeset.change(
                    status: "ok",
                    result: %{"ready" => true},
                    finished_at: now
                  )
                  |> Repo.update!()
                else
                  reason = "Время ожидания установки или регистрации истекло"

                  current
                  |> Ecto.Changeset.change(
                    status: "unknown",
                    result: %{"reason" => reason},
                    finished_at: now
                  )
                  |> Repo.update!()

                  node
                  |> Ecto.Changeset.change(install_status: "interrupted", install_error: reason)
                  |> Repo.update!()
                end

                true
              else
                false
              end
            end)

          changed? or expired?
        else
          changed?
        end
      end)

    if changed?, do: Bastion.Nodes.Events.broadcast()
    :ok
  end

  defp install_expired?(%Operation{} = operation, now) do
    {reference, limit} =
      if operation.status == "running",
        do: {operation.inserted_at, @ssh_install_timeout_seconds},
        else: {operation.updated_at, @registration_timeout_seconds}

    DateTime.diff(now, reference) >= limit
  end

  def cancel_stalled_install(%Node{} = node) do
    result =
      Repo.transaction(fn ->
        current = Repo.one!(from n in Node, where: n.id == ^node.id, lock: "FOR UPDATE")
        operation_id = current.install_progress["operation_id"]

        operation =
          if operation_id,
            do:
              Repo.one(
                from o in Operation,
                  where: o.id == ^operation_id and o.node_id == ^node.id,
                  lock: "FOR UPDATE"
              ),
            else: nil

        cond do
          Bastion.Fleet.connected?(current) ->
            Repo.rollback(:node_connected)

          is_nil(operation) or operation.status != "unknown" ->
            Repo.rollback(:not_stalled)

          true ->
            operation
            |> Ecto.Changeset.change(
              status: "error",
              result: %{"reason" => "Установка отменена оператором"},
              finished_at: DateTime.utc_now()
            )
            |> Repo.update!()

            current
            |> Ecto.Changeset.change(
              registration_token_hash: nil,
              install_status: "interrupted",
              install_error: "Установка отменена оператором"
            )
            |> Repo.update!()
        end
      end)

    if match?({:ok, _}, result), do: Bastion.Nodes.Events.broadcast()
    result
  end

  def recover_interrupted_installs do
    Repo.all(from o in Operation, where: o.action == "provision_node" and o.status == "running")
    |> Enum.each(fn operation ->
      Repo.transaction(fn ->
        operation
        |> Ecto.Changeset.change(
          status: "unknown",
          result: %{"reason" => "Bastion перезапущен во время SSH-установки"}
        )
        |> Repo.update!()

        node = Repo.get!(Node, operation.node_id)

        if node.install_progress["operation_id"] == operation.id do
          node
          |> Ecto.Changeset.change(
            install_status: "interrupted",
            install_error: "Результат установки неизвестен; повторите с тем же сервером"
          )
          |> Repo.update!()
        end
      end)
    end)

    Bastion.Nodes.Events.broadcast()
  end

  def install_stage(node_id, operation_id, stage)
      when stage in ~w(preflight download packages release systemd registration ready) do
    Repo.transaction(fn ->
      if node = Repo.one(from n in Node, where: n.id == ^node_id, lock: "FOR UPDATE") do
        operation = Repo.get(Operation, operation_id)

        if node.install_progress["operation_id"] == operation_id and
             operation && operation.status == "running" do
          node
          |> Ecto.Changeset.change(
            install_status: stage,
            install_progress: Map.put(node.install_progress, "stage", stage)
          )
          |> Repo.update!()
        end
      end
    end)

    Bastion.Nodes.Events.broadcast()
  end
end
