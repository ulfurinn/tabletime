defmodule TableTime.Discord.InteractionsTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Accounts
  alias TableTime.Discord.Interactions
  alias TableTime.Scheduling

  @not_set_up "Table Time isn't set up here yet. Someone with Manage Server can run /tabletime-setup."

  setup do
    stub_rest(fn :post, ["interactions" | _], _ -> {204, nil} end)
    guild = set_up_guild_fixture()
    host = member_fixture(guild)
    %{guild: guild, host: host, session: session_fixture(guild, host)}
  end

  defp counts(ctx) do
    Ash.load!(ctx.session, [:going_count], tenant: ctx.guild, authorize?: false).going_count
  end

  defp press(ctx, action, opts \\ []) do
    id = Keyword.get(opts, :session_id, ctx.session.id)
    member = Keyword.get_lazy(opts, :member, fn -> discord_member() end)
    interact(component(ctx.guild, "#{action}:#{id}", member))
  end

  describe "identity" do
    test "someone Table Time has never seen joins", ctx do
      member = discord_member(%{username: "new", nick: "Nick", roles: [5], permissions: 0})

      assert text(press(ctx, "join", member: member)) =~ "going"
      assert counts(ctx) == 1

      [participant] =
        Scheduling.list_participants!(tenant: ctx.guild, authorize?: false, load: [:user])

      assert participant.user.discord_id == member.discord_id

      assert [%{nickname: "Nick", roles: ["5"], manage_events?: false}] =
               Ash.load!(participant.user, :guild_memberships, authorize?: false).guild_memberships
    end

    test "permissions are refreshed", ctx do
      press(ctx, "join", member: discord_member(%{discord_id: 4242, permissions: 1 <<< 33}))
      assert membership(4242).manage_events?

      press(ctx, "join", member: discord_member(%{discord_id: 4242, permissions: 0}))
      refute membership(4242).manage_events?
    end

    test "unknown permissions leave the known ones alone", ctx do
      press(ctx, "join", member: discord_member(%{discord_id: 4243, permissions: 1 <<< 33}))
      press(ctx, "join", member: discord_member(%{discord_id: 4243, permissions: nil}))
      assert membership(4243).manage_events?
    end

    defp membership(discord_id) do
      Accounts.GuildMembership
      |> Ash.read!(authorize?: false, load: [:user])
      |> Enum.find(&(&1.user.discord_id == discord_id))
    end
  end

  describe "Join and Leave" do
    test "are idempotent", ctx do
      member = discord_member()

      press(ctx, "join", member: member)
      press(ctx, "join", member: member)
      assert counts(ctx) == 1

      press(ctx, "leave", member: member)
      assert counts(ctx) == 0
      assert text(press(ctx, "leave", member: member)) =~ "weren't going"
    end

    test "answer only the person who pressed", ctx do
      response = press(ctx, "join")
      assert response["type"] == 4
      assert response["data"]["flags"] == 64
      assert response["data"]["allowed_mentions"] == %{"parse" => []}
    end

    test "a full session says so", ctx do
      full = session_fixture(ctx.guild, ctx.host, %{capacity: 1})
      press(ctx, "join", session_id: full.id)
      assert text(press(ctx, "join", session_id: full.id)) == "Session is full."
    end

    test "a cancelled, finished or deleted session says so", ctx do
      Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
      assert text(press(ctx, "join")) == "Session is cancelled."

      over = session_fixture(ctx.guild, ctx.host)
      past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
      Ash.Seed.update!(over, %{ends_at: past})
      assert text(press(ctx, "join", session_id: over.id)) == "Session is over."

      assert text(press(ctx, "join", session_id: Ash.UUID.generate())) == "Session not found."
      assert text(press(ctx, "leave", session_id: Ash.UUID.generate())) =~ "weren't going"
    end

    test "another server's session is out of reach", ctx do
      other = set_up_guild_fixture()
      theirs = session_fixture(other, member_fixture(other))

      assert text(press(ctx, "join", session_id: theirs.id)) == "Session not found."
      assert Ash.load!(theirs, :going_count, tenant: other, authorize?: false).going_count == 0
    end

    test "the same person is separate in two servers", ctx do
      other = set_up_guild_fixture()
      theirs = session_fixture(other, member_fixture(other))
      member = discord_member(%{permissions: 1 <<< 33})

      press(ctx, "join", member: member)
      interact(component(other, "join:#{theirs.id}", %{member | permissions: 0}))

      assert counts(ctx) == 1
      assert Ash.load!(theirs, :going_count, tenant: other, authorize?: false).going_count == 1

      memberships =
        Accounts.GuildMembership
        |> Ash.read!(authorize?: false, load: [:user])
        |> Enum.filter(&(&1.user.discord_id == member.discord_id))
        |> Map.new(&{&1.guild_id, &1.manage_events?})

      assert memberships == %{ctx.guild.id => true, other.id => false}
    end
  end

  describe "before setup" do
    setup do
      %{plain: guild_fixture()}
    end

    test "everything but setup is refused", ctx do
      session = session_fixture(ctx.plain, member_fixture(ctx.plain))

      assert text(interact(component(ctx.plain, "join:#{session.id}", discord_member()))) ==
               @not_set_up

      assert text(interact(command(ctx.plain, ["tabletime", "book"], %{}, discord_member()))) ==
               @not_set_up

      assert choices(interact(autocomplete(ctx.plain, ["tabletime", "book"], {"venue", ""}))) ==
               []
    end

    test "a server that isn't known yet is refused too", ctx do
      interaction = component(%{ctx.plain | discord_id: 1}, "join:x", discord_member())
      assert text(interact(interaction)) == @not_set_up
    end
  end

  describe "/tabletime-setup" do
    setup do
      %{plain: guild_fixture(), admin: discord_member(%{permissions: 1 <<< 5})}
    end

    defp set_up(guild, member, timezone \\ "Europe/Stockholm") do
      options = %{"channel" => 700, "timezone" => timezone}
      interact(command(guild, ["tabletime-setup"], options, member))
    end

    test "sets the channel and the time zone", ctx do
      assert text(set_up(ctx.plain, ctx.admin)) =~ "<#700>"

      guild = Scheduling.get_guild!(ctx.plain.id, authorize?: false)
      assert guild.booking_channel_id == 700
      assert guild.default_timezone == "Europe/Stockholm"
    end

    test "is refused without Manage Server, whatever Discord let through", ctx do
      assert text(set_up(ctx.plain, discord_member(%{permissions: 1 <<< 33}))) =~ "not allowed"
      refute Scheduling.get_guild!(ctx.plain.id, authorize?: false).booking_channel_id
    end

    test "is refused for an unknown time zone", ctx do
      assert text(set_up(ctx.plain, ctx.admin, "Nowhere/Land")) =~ "time zone"
      refute Scheduling.get_guild!(ctx.plain.id, authorize?: false).booking_channel_id
    end

    test "suggests time zones", ctx do
      suggest = fn typed ->
        choices(interact(autocomplete(ctx.plain, ["tabletime-setup"], {"timezone", typed})))
      end

      assert [%{"name" => "Europe/Stockholm", "value" => "Europe/Stockholm"}] = suggest.("stockh")
      assert [%{"name" => "America/New_York"} | _] = suggest.("new york")
      assert length(suggest.("")) == 25
      assert suggest.("nowhere") == []
    end
  end

  test "a handler that fails still answers", ctx do
    interaction = %{component(ctx.guild, "join:x", discord_member()) | member: nil}

    log =
      capture_log(fn ->
        assert text(interact_failing(interaction)) == "Something went wrong. Try again."
      end)

    assert log =~ "Interaction failed"
  end

  test "an unknown button or command answers too", ctx do
    assert text(interact(component(ctx.guild, "nope:1", discord_member()))) =~ "isn't available"

    assert text(interact(command(ctx.guild, ["gone"], %{}, discord_member()))) =~
             "isn't available"
  end

  test "failing to answer isn't a crash", ctx do
    stub_rest(fn _, _, _ -> {404, %{"code" => 10_062, "message" => "Unknown interaction"}} end)

    assert capture_log(fn ->
             interaction = component(ctx.guild, "join:#{ctx.session.id}", discord_member())
             assert :ok = Interactions.handle(interaction)
           end) =~ "Unknown interaction"
  end
end
