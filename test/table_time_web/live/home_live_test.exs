defmodule TableTimeWeb.HomeLiveTest do
  use TableTimeWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "signed out, it offers Discord login", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#discord-login[href='/auth/user/discord']")
    assert has_element?(view, "#sign-in")
  end

  test "the meeple icon is the favicon", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(<link rel="icon" type="image/svg+xml" href="/images/meeple.svg")

    assert conn |> recycle() |> get("/images/meeple.svg") |> response(200) =~ "Delapouite"
  end

  test "a user without servers is told why", %{conn: conn} do
    conn = log_in_user(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#no-guilds")

    assert has_element?(
             view,
             ~s(a#install-bot[href^="https://discord.com/oauth2/authorize?"][href*="client_id=test-client-id"])
           )

    assert has_element?(view, "#sign-out")
  end

  test "a user with several servers chooses one", %{conn: conn} do
    user = user_fixture()
    [a, b] = for name <- ["A", "B"], do: guild_fixture(%{name: name})
    membership_fixture(user, a)
    membership_fixture(user, b)
    _not_mine = guild_fixture()

    {:ok, view, _html} = live(log_in_user(conn, user), ~p"/")

    assert has_element?(view, "#guild-switcher #add-server")
    assert has_element?(view, "#guild-#{a.id}")
    assert has_element?(view, "#guild-#{b.id}")

    assert view
           |> element("#guilds")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("li")
           |> Enum.count() == 2
  end

  test "a user with one server goes straight there", %{conn: conn} do
    user = user_fixture()
    guild = guild_fixture()
    membership_fixture(user, guild)

    assert {:error, {:live_redirect, %{to: to}}} = live(log_in_user(conn, user), ~p"/")
    assert to == ~p"/g/#{guild.id}"
  end
end
