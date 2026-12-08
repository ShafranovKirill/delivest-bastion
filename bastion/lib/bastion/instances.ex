defmodule Bastion.Instances do
  import Ecto.Query, warn: false

  alias Bastion.Instances.{Command, Instance}
  alias Bastion.Repo
  alias BastionWeb.Presence

  @topic "instances"
  @actions ~w(status update rollback agent_update start stop restart logs env_read env_write backup restore full_backup)
  @secret_args %{
    "env_write" => ["content"],
    "backup" => ["token"],
    "full_backup" => ["token"],
    "restore" => ["token"],
    "update" => ["token"]
  }
  @starting_actions ~w(start restart update rollback env_write)
  # An update may back up the database and wait 5 minutes for the site before it rolls back.
  @busy_window_seconds 45 * 60

  def actions, do: @actions

  def action_label("update"), do: "Обновление"
  def action_label("rollback"), do: "Откат"
  def action_label("agent_update"), do: "Обновление агента"
  def action_label("restart"), do: "Перезапуск"
  def action_label("stop"), do: "Выключение"
  def action_label("start"), do: "Включение"
  def action_label("logs"), do: "Логи"
  def action_label("status"), do: "Статус"
  def action_label("env_read"), do: "Чтение .env"
  def action_label("env_write"), do: "Запись .env"
  def action_label("backup"), do: "Бэкап"
  def action_label("full_backup"), do: "Полный слепок"
  def action_label("restore"), do: "Восстановление"
  def action_label(action), do: action

  def running_command(instance_id) do
    instance_id |> list_commands(1) |> Enum.find(&(&1.status in ["sent", "running"]))
  end

  def subscribe, do: Phoenix.PubSub.subscribe(Bastion.PubSub, @topic)

  def subscribe_commands(instance_id),
    do: Phoenix.PubSub.subscribe(Bastion.PubSub, commands_topic(instance_id))

  def list_instances do
    agent_online = Presence.online_ids()
    node_online = Bastion.Nodes.connected_instance_ids()

    Instance
    |> order_by([i], asc: i.name)
    |> Repo.all()
    |> Enum.map(&put_online(&1, agent_online, node_online))
  end

  def get_instance(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Instance{} = instance <- Repo.get(Instance, id) do
      put_online(instance, Presence.online_ids(), Bastion.Nodes.connected_instance_ids())
    else
      _ -> nil
    end
  end

  def update_client(%Instance{} = instance, attrs) do
    attrs =
      if instance.transport == "node",
        do:
          Map.drop(attrs, [
            "payment_due_on",
            "admin_login",
            "admin_password",
            :payment_due_on,
            :admin_login,
            :admin_password
          ]),
        else: attrs

    changeset = Instance.client_changeset(instance, attrs)

    changeset =
      case Ecto.Changeset.get_change(changeset, :admin_password) do
        password when is_binary(password) and password != "" ->
          Ecto.Changeset.put_change(
            changeset,
            :admin_password_encrypted,
            Bastion.Credentials.encrypt(password)
          )

        _ ->
          changeset
      end

    changeset
    |> Ecto.Changeset.delete_change(:admin_password)
    |> Repo.update()
    |> broadcast()
  end

  def register(id, info) do
    if managed?(id), do: {:error, :managed_by_node}, else: register_legacy(id, info)
  end

  defp register_legacy(id, info) do
    attrs = %{
      name: info["name"] || "#{id}",
      hosts: if(is_map(info["hosts"]), do: info["hosts"], else: %{}),
      agent_version: info["agent_version"],
      actions: Enum.filter(List.wrap(info["actions"]), &is_binary/1),
      capabilities: Enum.filter(List.wrap(info["capabilities"]), &is_binary/1)
    }

    (Repo.get(Instance, id) || %Instance{id: id})
    |> Instance.register_changeset(attrs)
    |> Ecto.Changeset.put_change(:last_seen_at, now())
    |> Repo.insert_or_update()
    |> broadcast()
  end

  def record_heartbeat(id, status) when is_map(status) do
    case Repo.get(Instance, id) do
      nil ->
        {:error, :not_found}

      %Instance{transport: "node"} ->
        {:error, :managed_by_node}

      instance ->
        result =
          instance
          |> Ecto.Changeset.change(
            status: status,
            last_seen_at: now(),
            capabilities:
              if(is_list(status["capabilities"]),
                do: Enum.filter(status["capabilities"], &is_binary/1),
                else: instance.capabilities
              )
          )
          |> Repo.update()
          |> broadcast()

        if match?({:ok, _}, result), do: confirm_agent_updates(id, status)
        result
    end
  end

  def update_checks(%Instance{} = instance, external, health, down_since \\ nil) do
    instance
    |> Ecto.Changeset.change(
      external: external,
      health: to_string(health),
      down_since: down_since,
      checked_at: now()
    )
    |> Repo.update()
    |> broadcast()
  end

  def delete_instance(%Instance{} = instance) do
    with {:ok, instance} <- Repo.delete(instance) do
      BastionWeb.Endpoint.broadcast("agent:#{instance.id}", "disconnect", %{})
      broadcast({:ok, instance}, :instance_deleted)
    end
  end

  def send_command(%Instance{} = instance, action, args \\ %{}, requested_by \\ nil) do
    cond do
      managed?(instance.id) ->
        {:error, :managed_by_node}

      action not in @actions ->
        {:error, :unknown_action}

      not MapSet.member?(Presence.online_ids(), instance.id) ->
        {:error, :offline}

      action in ["update", "agent_update"] and
        "release_manifest_v1" in instance.capabilities and
          not cached_release?(args["release"]) ->
        {:error, :release_required}

      action == "update" and "release_manifest_v1" not in instance.capabilities ->
        {:error, :agent_upgrade_required}

      action == "agent_update" and "release_manifest_v1" not in instance.capabilities and
          args != %{} ->
        {:error, :agent_upgrade_required}

      true ->
        {:ok, command} =
          Repo.insert(%Command{
            instance_id: instance.id,
            action: action,
            args: Map.drop(args, Map.get(@secret_args, action, [])),
            status: "sent",
            requested_by: requested_by
          })

        Phoenix.PubSub.broadcast(
          Bastion.PubSub,
          commands_topic(instance.id),
          {:push_command, %{command | args: args}}
        )

        broadcast({:ok, command}, :command_updated)
    end
  end

  def command_started(instance_id, command_id) do
    update_command(instance_id, command_id, fn command ->
      if command.status == "sent", do: [status: "running", started_at: now()], else: []
    end)
  end

  def command_finished(instance_id, command_id, ok?, output) do
    instance_id
    |> update_command(command_id, fn command ->
      if command.status in ["sent", "running"] do
        if command.action == "env_read" and ok?, do: broadcast_env(command, output)

        if command.action == "agent_update" and ok? and cached_release?(command.args["release"]) do
          [
            status: "running",
            output: "агент перезапускается; ждём подтверждения digest",
            started_at: command.started_at || now()
          ]
        else
          [
            status: if(ok?, do: "ok", else: "error"),
            output:
              if(command.action == "env_read" and ok?, do: nil, else: format_output(output)),
            finished_at: now()
          ]
        end
      else
        []
      end
    end)
    |> tap(&track_planned_stop/1)
  end

  def drop_lost_commands(instance_id, %{"running" => running}) do
    since = DateTime.add(now(), -lost_grace_seconds())
    running_id = running && running["id"]

    Command
    |> where([c], c.instance_id == ^instance_id and c.status in ["sent", "running"])
    |> where([c], c.inserted_at < ^since)
    |> then(&if(running_id, do: where(&1, [c], c.id != ^running_id), else: &1))
    |> Repo.all()
    |> Enum.reject(&is_map(&1.args["release"]))
    |> Enum.each(
      &expire_selected_command(
        &1,
        "агент не выполняет эту команду: он перезапустился и потерял её"
      )
    )
  end

  def drop_lost_commands(_instance_id, _status), do: :ok

  def expire_commands do
    since = DateTime.add(now(), -command_timeout_seconds())
    full_since = DateTime.add(now(), -full_backup_timeout_seconds())

    Command
    |> where(
      [c],
      c.status in ["sent", "running"] and
        ((c.action == "full_backup" and c.inserted_at < ^full_since) or
           (c.action != "full_backup" and c.inserted_at < ^since))
    )
    |> Repo.all()
    |> Enum.each(fn command ->
      timeout =
        if command.action == "full_backup",
          do: full_backup_timeout_seconds(),
          else: command_timeout_seconds()

      expire_selected_command(command, "нет результата от агента #{div(timeout, 60)} минут")
    end)
  end

  @doc false
  def expire_selected_command(%Command{} = selected, reason) when is_binary(reason) do
    result =
      Repo.transaction(fn ->
        query =
          from c in Command,
            where: c.id == ^selected.id and c.instance_id == ^selected.instance_id,
            lock: "FOR UPDATE"

        case Repo.one(query) do
          %Command{status: status} = current when status in ["sent", "running"] ->
            attrs = [
              status: "error",
              output: Enum.join(Enum.reject([current.output, reason], &is_nil/1), "\n"),
              finished_at: now()
            ]

            case current |> Ecto.Changeset.change(attrs) |> Repo.update() do
              {:ok, updated} -> updated
              {:error, error} -> Repo.rollback(error)
            end

          _ ->
            :unchanged
        end
      end)

    case result do
      {:ok, %Command{} = command} ->
        broadcast({:ok, command}, :command_updated)
        Bastion.Backups.command_finished(command)
        Bastion.Snapshots.command_finished(command)

      _ ->
        :ok
    end
  end

  defp lost_grace_seconds, do: Application.get_env(:bastion, :lost_command_grace_seconds, 60)

  defp command_timeout_seconds,
    do: Application.get_env(:bastion, :command_timeout_seconds, 10 * 60)

  defp full_backup_timeout_seconds,
    do: Application.get_env(:bastion, :full_backup_timeout_seconds, 60 * 60)

  def busy?(instance_id) do
    since = DateTime.add(now(), -@busy_window_seconds)
    full_since = DateTime.add(now(), -full_backup_timeout_seconds())
    settling_since = DateTime.add(now(), -settle_seconds())

    Command
    |> where([c], c.instance_id == ^instance_id)
    |> where(
      [c],
      (c.status in ["sent", "running"] and
         ((c.action == "full_backup" and c.inserted_at > ^full_since) or
            (c.action != "full_backup" and c.inserted_at > ^since))) or
        (c.action in ^@starting_actions and c.finished_at > ^settling_since)
    )
    |> Repo.exists?()
  end

  defp settle_seconds, do: Application.get_env(:bastion, :settle_after_start_seconds, 120)

  def list_commands(instance_id, limit \\ 20) do
    Command
    |> where([c], c.instance_id == ^instance_id)
    |> order_by([c], desc: c.inserted_at, desc: c.id)
    |> limit(^limit)
    |> Repo.all()
  end

  def get_command(instance_id, id) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.one(from c in Command, where: c.id == ^id and c.instance_id == ^instance_id)
    else
      _ -> nil
    end
  end

  def last_update_command(instance_id) do
    Command
    |> where([c], c.instance_id == ^instance_id and c.action == "update")
    |> order_by([c], desc: c.inserted_at, desc: c.id)
    |> limit(1)
    |> Repo.one()
  end

  def last_successful_operations(instance_id) do
    commands =
      Command
      |> where([c], c.instance_id == ^instance_id and c.status == "ok")
      |> where([c], c.action in ["update", "restore"])
      |> distinct([c], c.action)
      |> order_by(
        [c],
        asc: c.action,
        desc: fragment("COALESCE(?, ?, ?)", c.finished_at, c.started_at, c.inserted_at),
        desc: c.id
      )
      |> Repo.all()

    %{
      update: Enum.find(commands, &(&1.action == "update")),
      restore: Enum.find(commands, &(&1.action == "restore"))
    }
  end

  def broadcast_instance(%Instance{} = instance) do
    broadcast({:ok, instance})
  end

  defp update_command(instance_id, command_id, changes) do
    with {:ok, command_id} <- Ecto.UUID.cast(command_id) do
      result =
        Repo.transaction(fn ->
          query =
            from c in Command,
              where: c.id == ^command_id and c.instance_id == ^instance_id,
              lock: "FOR UPDATE"

          case Repo.one(query) do
            nil ->
              Repo.rollback(:not_found)

            command ->
              attrs = if is_function(changes, 1), do: changes.(command), else: changes

              if attrs == [] do
                {:unchanged, command}
              else
                case command |> Ecto.Changeset.change(attrs) |> Repo.update() do
                  {:ok, updated} -> {:changed, updated}
                  {:error, reason} -> Repo.rollback(reason)
                end
              end
          end
        end)

      case result do
        {:ok, {:changed, command}} -> broadcast({:ok, command}, :command_updated)
        {:ok, {:unchanged, command}} -> {:ok, command}
        {:error, reason} -> {:error, reason}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  def pending_commands(instance_id) do
    if release_capable?(Repo.get(Instance, instance_id)) do
      Command
      |> where([c], c.instance_id == ^instance_id and c.status in ["sent", "running"])
      |> where([c], c.action in ["update", "agent_update"])
      |> order_by([c], asc: c.inserted_at)
      |> Repo.all()
      |> Enum.filter(&cached_release?(&1.args["release"]))
    else
      []
    end
  end

  def retry_command(%Instance{} = instance, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Command{status: status} = command <-
           Repo.get_by(Command, id: id, instance_id: instance.id),
         true <-
           status in ["sent", "running"] and command.action in ["update", "agent_update"] and
             release_capable?(Repo.get(Instance, instance.id)) and
             cached_release?(command.args["release"]) do
      Phoenix.PubSub.broadcast(
        Bastion.PubSub,
        commands_topic(instance.id),
        {:push_command, command}
      )

      {:ok, command}
    else
      _ -> {:error, :not_found}
    end
  end

  defp cached_release?(%{"version" => version} = manifest) do
    case Bastion.Releases.get(version) do
      %{manifest: ^manifest} -> true
      _ -> false
    end
  end

  defp cached_release?(_), do: false

  defp confirm_agent_updates(instance_id, %{"agent" => %{"digest" => digest}})
       when is_binary(digest) do
    Command
    |> where(
      [c],
      c.instance_id == ^instance_id and c.action == "agent_update" and c.status == "running"
    )
    |> Repo.all()
    |> Enum.each(fn command ->
      update_command(instance_id, command.id, fn current ->
        if current.status == "running" and
             current.output == "агент перезапускается; ждём подтверждения digest" and
             get_in(current.args, ["release", "images", "agent"]) == digest,
           do: [status: "ok", output: "подтверждён digest агента #{digest}", finished_at: now()],
           else: []
      end)
    end)
  end

  defp confirm_agent_updates(_instance_id, _status), do: :ok

  defp release_capable?(%Instance{capabilities: capabilities}),
    do: "release_manifest_v1" in capabilities

  defp release_capable?(_), do: false

  # The .env holds secrets, so it goes to the open pages and never to the database.
  defp broadcast_env(command, content) when is_binary(content),
    do: Phoenix.PubSub.broadcast(Bastion.PubSub, @topic, {:env_loaded, command, content})

  defp broadcast_env(_command, _content), do: :ok

  defp track_planned_stop({:ok, %Command{status: "ok", action: action} = command}) do
    stopped_at =
      cond do
        action == "stop" -> now()
        action in @starting_actions -> nil
        true -> :keep
      end

    with true <- stopped_at != :keep,
         %Instance{} = instance <- Repo.get(Instance, command.instance_id) do
      instance |> Ecto.Changeset.change(stopped_at: stopped_at) |> Repo.update() |> broadcast()
    end
  end

  defp track_planned_stop(_result), do: :ok

  defp format_output(output) when is_binary(output), do: output
  defp format_output(nil), do: nil
  defp format_output(output), do: Jason.encode!(output, pretty: true)

  defp put_online(%Instance{transport: "node"} = instance, _agent_online, node_online),
    do: %{instance | online: MapSet.member?(node_online, instance.id)}

  defp put_online(instance, agent_online, _node_online),
    do: %{instance | online: MapSet.member?(agent_online, instance.id)}

  defp broadcast(result, event \\ :instance_updated)

  defp broadcast({:ok, record} = result, event) do
    Phoenix.PubSub.broadcast(Bastion.PubSub, @topic, {event, record})
    result
  end

  defp broadcast(error, _event), do: error

  defp commands_topic(instance_id), do: "agent_commands:#{instance_id}"

  defp managed?(id) do
    case Repo.get(Instance, id) do
      %Instance{transport: "node"} -> true
      _ -> false
    end
  end

  defp now, do: DateTime.utc_now(:second)
end
