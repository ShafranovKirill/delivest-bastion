defmodule Bastion.BackupSpace do
  @moduledoc "Checks Bastion's backup staging space and reports skipped scheduled backups."

  use Oban.Worker,
    queue: :telegram,
    max_attempts: 3,
    unique: [
      fields: [:worker, :args],
      keys: [:day],
      period: 86_400,
      states: [:available, :scheduled, :executing, :retryable, :completed, :discarded, :cancelled]
    ]

  alias Bastion.Telegram

  @gib 1024 * 1024 * 1024
  @minimum_bytes 2 * @gib

  def check(requested_by) do
    probe = Application.get_env(:bastion, :backup_free_space_probe, &available_bytes/0)

    case probe.() do
      {:ok, bytes} when is_integer(bytes) and bytes >= @minimum_bytes ->
        :ok

      {:ok, bytes} when is_integer(bytes) and bytes >= 0 ->
        warn_if_scheduled(requested_by, bytes)
        {:error, :backup_disk_low}

      _ ->
        warn_if_scheduled(requested_by, nil)
        {:error, :backup_disk_unknown}
    end
  end

  def error_message(:backup_disk_low), do: "на диске Бастиона свободно меньше 2 ГиБ"

  def error_message(:backup_disk_unknown),
    do: "не удалось определить свободное место на диске Бастиона"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"available_bytes" => bytes}}) do
    if Telegram.configured?() do
      case Telegram.send_message(warning(bytes)) do
        {:ok, _message} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      :ok
    end
  end

  defp warn_if_scheduled("расписание", bytes) do
    if Telegram.configured?() do
      day =
        DateTime.utc_now()
        |> DateTime.add(3, :hour)
        |> DateTime.to_date()
        |> Date.to_iso8601()

      %{day: day, available_bytes: bytes}
      |> new()
      |> Oban.insert()
    end
  end

  defp warn_if_scheduled(_requested_by, _bytes), do: :ok

  defp warning(nil),
    do:
      "Запланированные бэкапы пропущены: не удалось определить свободное место на диске Бастиона."

  defp warning(bytes) do
    gib = div(bytes * 100, @gib) / 100
    available = :erlang.float_to_binary(gib, decimals: 2) |> String.replace(".", ",")
    "Запланированные бэкапы пропущены: свободно #{available} ГиБ, нужно минимум 2 ГиБ."
  end

  defp available_bytes do
    with {:ok, path} <- Plug.Upload.random_file("backup-space") do
      try do
        case System.cmd("df", ["-Pk", "--", "/", path], stderr_to_stdout: true) do
          {output, 0} -> parse_available_bytes(output)
          {_output, _status} -> {:error, :df_failed}
        end
      after
        Plug.Upload.delete(path)
      end
    end
  rescue
    ErlangError -> {:error, :df_failed}
  end

  defp parse_available_bytes(output) do
    case String.split(output, "\n", trim: true) do
      [_header, root, staging] ->
        with {:ok, root_kib} <- available_kib(root),
             {:ok, staging_kib} <- available_kib(staging) do
          {:ok, min(root_kib, staging_kib) * 1024}
        end

      _ ->
        {:error, :invalid_df_output}
    end
  end

  defp available_kib(row) do
    with [_filesystem, _blocks, _used, available, _percentage, _mount] <-
           String.split(row, ~r/\s+/, parts: 6, trim: true),
         {kib, ""} when kib >= 0 <- Integer.parse(available) do
      {:ok, kib}
    else
      _ -> {:error, :invalid_df_output}
    end
  end
end
