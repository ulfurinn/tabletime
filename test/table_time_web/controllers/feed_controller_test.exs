defmodule TableTimeWeb.FeedControllerTest do
  # Not async: it changes the log level.
  use TableTimeWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import TableTime.ICSChecker

  alias TableTime.Accounts
  alias TableTime.Scheduling

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    session = session_fixture(guild, host)
    %{guild: guild, host: host, session: session}
  end

  defp guild_path(guild), do: "/ics/g/#{guild.ics_token}.ics"
  defp user_path(user), do: "/ics/u/#{user.ics_token}.ics"

  defp events(conn), do: conn |> response(200) |> assert_valid_ics() |> Map.get(:events)

  test "serves both feeds as calendars", %{conn: conn} = ctx do
    for path <- [guild_path(ctx.guild), user_path(ctx.host)] do
      conn = get(conn, path)

      assert [%{summary: "Game night"}] = events(conn)
      assert get_resp_header(conn, "content-type") == ["text/calendar; charset=utf-8"]
      assert get_resp_header(conn, "cache-control") == ["private, no-cache"]
      assert [~s(") <> _] = get_resp_header(conn, "etag")
      assert get_resp_header(conn, "set-cookie") == []
    end
  end

  test "any client gets it, whatever it accepts", %{conn: conn} = ctx do
    conn = conn |> put_req_header("accept", "application/json") |> get(guild_path(ctx.guild))
    assert [_] = events(conn)
  end

  test "answers HEAD", %{conn: conn} = ctx do
    conn = head(conn, guild_path(ctx.guild))
    assert response(conn, 200) == ""
    assert [_] = get_resp_header(conn, "etag")
  end

  describe "404" do
    test "for links that don't exist", %{conn: conn} = ctx do
      for kind <- ["g", "u"],
          file <- [
            "nope.ics",
            ".ics",
            "a%00b.ics",
            String.duplicate("a", 43) <> ".ics",
            ctx.guild.id <> ".ics",
            "#{ctx.guild.discord_id}.ics"
          ] do
        assert conn |> get("/ics/#{kind}/#{file}") |> response(404)
      end
    end

    test "without the extension", %{conn: conn} = ctx do
      assert conn |> get("/ics/g/#{ctx.guild.ics_token}") |> response(404)
      assert conn |> get("/ics/u/#{ctx.host.ics_token}") |> response(404)
    end

    test "for replaced links", %{conn: conn} = ctx do
      Scheduling.rotate_guild_ics_token!(ctx.guild, authorize?: false)
      Accounts.rotate_user_ics_token!(ctx.host, actor: ctx.host)
      assert conn |> get(guild_path(ctx.guild)) |> response(404)
      assert conn |> get(user_path(ctx.host)) |> response(404)
    end
  end

  describe "parameters of a user's feed" do
    test "one server", %{conn: conn} = ctx do
      path = user_path(ctx.host)
      assert [_] = conn |> get(path, %{"guild" => ctx.guild.id}) |> events()
      assert [] = conn |> get(path, %{"guild" => guild_fixture().id}) |> events()
    end

    test "nonsense", %{conn: conn} = ctx do
      path = user_path(ctx.host)

      for query <- ["guild=x", "guild=%00", "guild[]=x", "guild[a]=x"] do
        assert [] = conn |> get(path <> "?" <> query) |> events()
      end

      for query <- ["guild=", "interested[]=1", "interested=no"] do
        assert [_] = conn |> get(path <> "?" <> query) |> events()
      end
    end

    test "interest", %{conn: conn} = ctx do
      user = member_fixture(ctx.guild)
      Scheduling.mark_interested!(ctx.session.id, actor: user, tenant: ctx.guild)
      path = user_path(user)

      assert [] = conn |> get(path) |> events()
      assert [_] = conn |> get(path <> "?interested=1") |> events()
    end
  end

  describe "a client that has the feed" do
    setup %{conn: conn} = ctx do
      [etag] = conn |> get(guild_path(ctx.guild)) |> get_resp_header("etag")
      %{etag: etag}
    end

    test "isn't sent it again", %{conn: conn, etag: etag} = ctx do
      for header <- [etag, "W/" <> etag, ~s("other", ) <> etag, "*"] do
        conn = conn |> put_req_header("if-none-match", header) |> get(guild_path(ctx.guild))
        assert {header, response(conn, 304)} == {header, ""}
        assert get_resp_header(conn, "etag") == [etag]
      end
    end

    test "is sent it after a change", %{conn: conn, etag: etag} = ctx do
      Scheduling.update_session!(ctx.session, %{title: "New"},
        tenant: ctx.guild,
        authorize?: false
      )

      conn = conn |> put_req_header("if-none-match", etag) |> get(guild_path(ctx.guild))
      assert [%{summary: "New"}] = events(conn)
      assert get_resp_header(conn, "etag") != [etag]
    end
  end

  describe "the log" do
    # At prod's level, where the database's own log is off.
    setup do
      level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: level) end)
    end

    test "doesn't have the links, which are secrets", %{conn: conn} = ctx do
      log =
        capture_log(fn ->
          conn |> get(guild_path(ctx.guild)) |> response(200)
          conn |> get(user_path(ctx.host)) |> response(200)
          conn |> get("/ics/g/#{ctx.guild.ics_token}") |> response(404)
        end)

      refute log =~ ctx.guild.ics_token
      refute log =~ ctx.host.ics_token
    end

    test "has other requests", %{conn: conn} do
      assert capture_log(fn -> get(conn, "/healthz") end) =~ "GET /healthz"
    end
  end
end
