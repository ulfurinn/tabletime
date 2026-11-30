defmodule TableTime.Discord.InterestSyncTest do
  use TableTime.DataCase, async: true

  import Ecto.Query
  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Discord.Guilds
  alias TableTime.Discord.InterestSync
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  setup do
    guild = set_up_guild_fixture()
    host = member_fixture(guild)
    session = session_fixture(guild, host) |> Ash.Seed.update!(%{discord_event_id: 500})
    %{guild: guild, host: host, session: session}
  end

  defp entry(discord_id, attrs \\ %{}) do
    Map.merge(
      %{
        "user" => %{"id" => "#{discord_id}", "username" => "u#{discord_id}"},
        "member" => %{"nick" => "Nick", "roles" => ["5"]}
      },
      attrs
    )
  end

  defp interested_on_discord(entries) do
    stub_rest(fn :get, ["guilds", _, "scheduled-events", "500", "users"], _ ->
      {200, entries}
    end)
  end

  defp run(ctx), do: InterestSync.run(ctx.session.id, ctx.guild.id)

  defp interested(ctx) do
    Scheduling.list_interests!(tenant: ctx.guild, authorize?: false, load: [:user])
    |> Enum.map(& &1.user.discord_id)
    |> Enum.sort()
  end

  defp jobs(ctx) do
    Repo.all(from j in Oban.Job, where: like(j.worker, "%ReconcileInterest%"))
    |> Enum.filter(&(&1.args["primary_key"]["id"] == ctx.session.id))
  end

  test "people who are interested on Discord are, and others no longer", ctx do
    gone = member_fixture(ctx.guild)

    Scheduling.mark_interested!(ctx.session.id, actor: gone, tenant: ctx.guild)

    known = member_fixture(ctx.guild)
    unknown_id = unique_discord_id()
    interested_on_discord([entry(known.discord_id), entry(unknown_id)])

    assert :ok = run(ctx)
    assert interested(ctx) == Enum.sort([known.discord_id, unknown_id])

    # Again, and nothing changes.
    assert :ok = run(ctx)
    assert interested(ctx) == Enum.sort([known.discord_id, unknown_id])
  end

  test "someone who unticks it is removed", ctx do
    id = unique_discord_id()
    interested_on_discord([entry(id)])
    run(ctx)

    interested_on_discord([])
    assert :ok = run(ctx)
    assert interested(ctx) == []
  end

  test "going is untouched", ctx do
    Scheduling.join_session!(ctx.session.id, actor: ctx.host, tenant: ctx.guild)
    interested_on_discord([])
    run(ctx)

    assert [_] = Scheduling.list_participants!(tenant: ctx.guild, authorize?: false)
  end

  test "what's known of a member's permissions is kept", ctx do
    moderator = member_fixture(ctx.guild, %{manage_events?: true})
    interested_on_discord([entry(moderator.discord_id)])
    run(ctx)

    assert [%{manage_events?: true, nickname: "Nick"}] =
             Ash.load!(moderator, :guild_memberships, authorize?: false).guild_memberships
  end

  test "people who left the server, and bots, don't count", ctx do
    left = entry(unique_discord_id()) |> Map.delete("member")
    null = entry(unique_discord_id(), %{"member" => nil})
    bot = entry(1, %{"user" => %{"id" => "1", "username" => "bot", "bot" => true}})
    interested_on_discord([left, null, bot])

    assert :ok = run(ctx)
    assert interested(ctx) == []
  end

  test "a failed lookup removes nobody", ctx do
    Scheduling.mark_interested!(ctx.session.id, actor: ctx.host, tenant: ctx.guild)

    stub_rest(fn _, _, _ -> {500, %{}} end)
    assert {:error, _} = run(ctx)

    stub_rest(fn _, _, _ -> {429, %{"retry_after" => 4}} end)
    assert {:snooze, 4} = run(ctx)

    stub_rest(fn _, _, _ -> {404, %{}} end)
    assert :ok = run(ctx)

    assert interested(ctx) == [ctx.host.discord_id]
  end

  test "sessions that are over aren't asked about", ctx do
    Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
    stub_rest(fn _, _, _ -> flunk("no call expected") end)

    assert :ok = run(ctx)
  end

  test "an event deleted while the bot was away cancels its session", ctx do
    stub_rest(fn _, _, _ -> {404, %{"code" => 10_070}} end)
    assert :ok = run(ctx)
    assert Ash.reload!(ctx.session, tenant: ctx.guild, authorize?: false).status == :cancelled
  end

  test "but not once the event had begun", ctx do
    past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
    Ash.Seed.update!(ctx.session, %{discord_event_starts_at: past})
    stub_rest(fn _, _, _ -> {404, %{"code" => 10_070}} end)

    assert :ok = run(ctx)
    assert Ash.reload!(ctx.session, tenant: ctx.guild, authorize?: false).status == :scheduled
  end

  describe "request/2" do
    test "queues one run for a burst", ctx do
      InterestSync.request(ctx.guild.discord_id, 500)
      InterestSync.request(ctx.guild.discord_id, 500)

      assert [%{queue: "discord"}] = jobs(ctx)
    end

    test "queues another run while one is under way", ctx do
      InterestSync.request(ctx.guild.discord_id, 500)
      Repo.update_all(Oban.Job, set: [state: "executing"])
      InterestSync.request(ctx.guild.discord_id, 500)

      assert [_, _] = jobs(ctx)
    end

    test "events that aren't ours are ignored", ctx do
      other = set_up_guild_fixture()

      assert :ok = InterestSync.request(ctx.guild.discord_id, 999)
      assert :ok = InterestSync.request(1, 500)
      # The right event ID, from the wrong server.
      assert :ok = InterestSync.request(other.discord_id, 500)
      assert jobs(ctx) == []
    end

    test "the job runs in the session's guild", ctx do
      id = unique_discord_id()
      interested_on_discord([entry(id)])
      InterestSync.request(ctx.guild.discord_id, 500)

      [job] = jobs(ctx)

      assert :ok =
               Oban.Testing.perform_job(Session.ReconcileInterest.Worker, job.args, repo: Repo)

      assert interested(ctx) == [id]
    end
  end

  test "connecting catches up with what happened meanwhile", ctx do
    Guilds.available(%{id: ctx.guild.discord_id, name: "G"})
    assert [_] = jobs(ctx)
  end
end
