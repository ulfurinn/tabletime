defmodule TableTimeWeb.AuthControllerTest do
  use TableTimeWeb.ConnCase, async: true

  test "the sign-in page offers Discord", %{conn: conn} do
    html = conn |> get(~p"/sign-in") |> html_response(200)
    assert html =~ "/auth/user/discord"
  end

  test "the Discord request phase redirects to Discord with the right scopes", %{conn: conn} do
    conn = get(conn, "/auth/user/discord")
    location = conn |> redirected_to(302) |> URI.parse()

    assert location.host == "discord.com"
    assert location.path == "/oauth2/authorize"

    query = URI.decode_query(location.query)
    assert query["client_id"] == "test-client-id"
    assert query["scope"] == "identify guilds guilds.members.read"
    assert query["redirect_uri"] == TableTimeWeb.Endpoint.url() <> "/auth/user/discord/callback"
  end
end
