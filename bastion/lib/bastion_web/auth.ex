defmodule BastionWeb.Auth do
  import Plug.Conn
  import Phoenix.Controller

  use BastionWeb, :verified_routes

  def valid_credentials?(login, password) when is_binary(login) and is_binary(password) do
    expected_login = Application.get_env(:bastion, :admin_login, "admin")
    expected_password = Application.get_env(:bastion, :admin_password)

    is_binary(expected_password) and
      Plug.Crypto.secure_compare(login, expected_login) and
      Plug.Crypto.secure_compare(password, expected_password)
  end

  def valid_credentials?(_login, _password), do: false

  def require_admin(conn, _opts) do
    if current_admin?(get_session(conn, :admin)) do
      conn
    else
      path = if conn.method == "GET", do: return_path(conn)

      conn =
        if path,
          do: put_session(conn, :incident_path, path),
          else: delete_session(conn, :incident_path)

      conn |> redirect(to: ~p"/login") |> halt()
    end
  end

  defp return_path(%{request_path: "/landing", query_params: %{"tab" => "leads"} = p}),
    do: BastionWeb.LeadLive.legacy(Map.take(p, ~w(lead period)))

  defp return_path(%{request_path: path}) do
    if Regex.match?(~r"^/(monitoring/incidents|leads)/[1-9][0-9]{0,18}$", path), do: path
  end

  def on_mount(:require_admin, _params, session, socket) do
    case session["admin"] do
      admin when is_binary(admin) ->
        if current_admin?(admin) do
          socket =
            socket
            |> Phoenix.Component.assign(:current_admin, admin)
            |> Phoenix.LiveView.attach_hook(:admin_access_params, :handle_params, &check_params/3)
            |> Phoenix.LiveView.attach_hook(:admin_access_event, :handle_event, &check_event/3)
            |> Phoenix.LiveView.attach_hook(:admin_access_info, :handle_info, &check_info/2)
            |> Phoenix.LiveView.attach_hook(:admin_access_async, :handle_async, &check_async/3)

          {:cont, socket}
        else
          {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/login")}
        end

      _ ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/login")}
    end
  end

  def current_admin?(admin) when is_binary(admin) do
    expected = Application.get_env(:bastion, :admin_login, "admin")
    is_binary(expected) and Plug.Crypto.secure_compare(admin, expected)
  end

  def current_admin?(_), do: false

  defp check_params(_params, _uri, socket), do: check_access(socket)
  defp check_event(_event, _params, socket), do: check_access(socket)
  defp check_info(_message, socket), do: check_access(socket)
  defp check_async(_name, _result, socket), do: check_access(socket)

  defp check_access(socket) do
    if current_admin?(socket.assigns.current_admin),
      do: {:cont, socket},
      else: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/login")}
  end
end
