defmodule BastionWeb.BackupStorageLiveTest do
  use BastionWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Bastion.BackupStorage

  test "an admin can save external S3 and switch to local without losing the external profile", %{
    conn: conn
  } do
    conn = init_test_session(conn, %{"admin" => "admin"})
    {:ok, view, _} = live(conn, ~p"/settings/s3")

    form(view, "#backup-storage-form", backup_storage: %{mode: "external"})
    |> render_change()

    assert has_element?(view, "#backup_storage_url")

    form(view, "#backup-storage-form",
      backup_storage: %{
        mode: "external",
        url: "https://objects.example.test",
        bucket: "backups",
        region: "us-east-1",
        access_key: "external-access",
        password: "my-external-secret"
      }
    )
    |> render_submit()

    external = BackupStorage.current()
    assert external.mode == "external"
    render_submit(view, "save", %{"revision" => "0", "backup_storage" => %{"mode" => "local"}})
    assert BackupStorage.current().mode == "external"
    refute external.encrypted_secret == "my-external-secret"
    assert has_element?(view, "#backup_storage_password[value='']")

    form(view, "#backup-storage-form", backup_storage: %{mode: "local"})
    |> render_change()

    refute has_element?(view, "#backup_storage_url")

    form(view, "#backup-storage-form", backup_storage: %{mode: "local"})
    |> render_submit()

    assert {:ok, :primary} = BackupStorage.current() |> BackupStorage.target()
    assert {:ok, %{secret_key: "my-external-secret"}} = BackupStorage.target(external.id)
  end
end
