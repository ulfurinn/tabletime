defmodule TableTime.Discord.MembershipRefreshTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Accounts.GuildMembership
  alias TableTime.Discord.MembershipRefresh

  setup do
    guild = set_up_guild_fixture()
    user = user_fixture()
    membership = membership_fixture(user, guild, %{manage_events?: true, nickname: "Old"})
    %{guild: guild, user: user, membership: age(membership)}
  end

  defp age(membership) do
    Ash.Seed.update!(membership, %{synced_at: DateTime.add(DateTime.utc_now(), -2, :day)})
  end

  defp discord(ctx, member_answer, opts \\ []) do
    id = to_string(ctx.guild.discord_id)

    guild = %{
      "id" => id,
      "owner_id" => "1",
      "roles" => [
        %{"id" => id, "permissions" => "0"},
        %{"id" => "5", "permissions" => to_string(opts[:role] || 0)}
      ]
    }

    stub_rest(fn
      :get, ["guilds", ^id], _ -> opts[:guild] || {200, guild}
      :get, ["guilds", ^id, "members", _], _ -> member_answer
    end)
  end

  defp reload(membership), do: Ash.get(GuildMembership, membership.id, authorize?: false)

  test "refreshes the nickname, roles and permissions", ctx do
    discord(ctx, {200, %{"nick" => "New", "roles" => ["5"]}}, role: 32)

    assert :ok = MembershipRefresh.run(ctx.membership.id)

    assert {:ok, %{nickname: "New", roles: ["5"], manage_events?: false, manage_guild?: true}} =
             reload(ctx.membership)
  end

  test "someone who left loses access", ctx do
    discord(ctx, {404, %{"code" => 10_007}})

    assert :ok = MembershipRefresh.run(ctx.membership.id)
    assert {:error, _} = reload(ctx.membership)
  end

  test "any other failure changes nothing", ctx do
    for answer <- [{500, %{}}, {403, %{"code" => 50_001}}, {404, %{"code" => 10_004}}] do
      discord(ctx, answer)
      MembershipRefresh.run(ctx.membership.id)
      assert {:ok, %{manage_events?: true, nickname: "Old"}} = reload(ctx.membership)
    end

    discord(ctx, {200, %{"nick" => nil, "roles" => []}}, guild: {500, %{}})
    assert {:error, _} = MembershipRefresh.run(ctx.membership.id)
    assert {:ok, %{manage_events?: true}} = reload(ctx.membership)

    discord(ctx, {429, %{"retry_after" => 2}})
    assert {:snooze, 2} = MembershipRefresh.run(ctx.membership.id)
  end

  test "only memberships out of date, of active guilds, are due", ctx do
    fresh = membership_fixture(user_fixture(), ctx.guild)
    inactive_guild = guild_fixture()
    inactive = membership_fixture(user_fixture(), inactive_guild) |> age()
    TableTime.Scheduling.deactivate_guild!(inactive_guild, authorize?: false)

    discord(ctx, {200, %{"nick" => "New", "roles" => []}})
    AshOban.Test.schedule_and_run_triggers({GuildMembership, :refresh})

    assert {:ok, %{nickname: "New"}} = reload(ctx.membership)
    assert {:ok, %{nickname: nil}} = reload(fresh)
    assert {:ok, %{nickname: nil}} = reload(inactive)
  end
end
