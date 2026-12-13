defmodule TableTime.Discord.SessionSyncTest do
  use TableTime.DataCase, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import Ecto.Query, only: [from: 2]
  import TableTime.Fixtures

  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    %{guild: guild, host: member_fixture(guild)}
  end

  # A Discord where everything works: events are numbered from 500, messages 600.
  defp discord_works do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["guilds", _, "scheduled-events"], _ -> {200, %{"id" => next_event_id()}}
      :post, ["channels", _, "messages"], _ -> {200, %{"id" => "600"}}
      :patch, _, _ -> {200, %{}}
    end)
  end

  # Stubs run in the test's process.
  defp next_event_id do
    id = Process.get(:next_event_id, 500)
    Process.put(:next_event_id, id + 1)
    to_string(id)
  end

  defp run(ctx, session), do: SessionSync.run(session.id, ctx.guild.id)

  defp reload(ctx, session) do
    Scheduling.get_session!(session.id,
      tenant: ctx.guild,
      authorize?: false,
      load: [:needs_discord_sync?]
    )
  end

  defp synced(ctx, session) do
    discord_works()
    assert :ok = run(ctx, session)
    flush()
    reload(ctx, session)
  end

  defp flush do
    receive do
      {:discord, _, _, _} -> flush()
    after
      0 -> :ok
    end
  end

  defp cancel(ctx, session),
    do: Scheduling.cancel_session!(session, actor: ctx.host, tenant: ctx.guild, authorize?: false)

  defp start_now(session) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    starts_at = DateTime.add(now, -60)
    Ash.Seed.update!(session, %{starts_at: starts_at, discord_event_starts_at: starts_at})
  end

  test "a new session gets an event and a message", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    discord_works()

    assert :ok = run(ctx, session)

    events = ["guilds", to_string(ctx.guild.discord_id), "scheduled-events"]
    assert_received {:discord, :post, ^events, %{"entity_type" => 3}}

    assert_received {:discord, :post, ["channels", "700", "messages"],
                     %{"nonce" => nonce, "enforce_nonce" => true}}

    assert String.length(nonce) <= 25

    session = reload(ctx, session)
    assert session.discord_event_id == 500
    assert session.discord_message_id == 600
    assert session.discord_channel_id == 700
    refute session.needs_discord_sync?
  end

  test "an edit updates both in place", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    Scheduling.update_session!(session, %{title: "Renamed"}, tenant: ctx.guild, authorize?: false)
    assert :ok = run(ctx, session)

    events = ["guilds", to_string(ctx.guild.discord_id), "scheduled-events", "500"]
    assert_received {:discord, :patch, ^events, %{"name" => "Renamed"}}
    assert_received {:discord, :patch, ["channels", "700", "messages", "600"], _}
    refute_received {:discord, :post, _, _}
  end

  describe "the event's baseline" do
    defp answered(id, body),
      do:
        {200,
         Map.merge(body, %{
           "id" => id,
           "description" => "As Discord has it",
           "entity_metadata" => %{"location" => "Somewhere"}
         })}

    test "is what Discord answered when the event was made", ctx do
      session = session_fixture(ctx.guild, ctx.host)

      stub_rest(fn
        :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
        :post, ["guilds", _, "scheduled-events"], body -> answered("500", body)
        :post, ["channels", _, "messages"], _ -> {200, %{"id" => "600"}}
      end)

      assert :ok = run(ctx, session)
      session = reload(ctx, session)

      assert session.discord_event_name == "Game night"
      assert session.discord_event_description == "As Discord has it"
      assert session.discord_event_location == "Somewhere"
      assert session.discord_event_starts_at == session.starts_at
      assert session.discord_event_ends_at == session.ends_at
    end

    test "is what Discord answered when the event was changed", ctx do
      session = synced(ctx, session_fixture(ctx.guild, ctx.host))

      Scheduling.update_session!(session, %{title: "Renamed"},
        tenant: ctx.guild,
        authorize?: false
      )

      stub_rest(fn
        :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
        :patch, ["guilds" | _], body -> answered("500", body)
        :patch, _, _ -> {200, %{}}
      end)

      assert :ok = run(ctx, session)
      session = reload(ctx, session)
      assert session.discord_event_name == "Renamed"
      assert session.discord_event_location == "Somewhere"
    end

    test "is forgotten with the event", ctx do
      session = synced(ctx, session_fixture(ctx.guild, ctx.host))
      Ash.Seed.update!(session, %{discord_event_name: "Game night"})

      session = TableTime.Discord.Event.forget(reload(ctx, session), ctx.guild)

      assert session.discord_event_name == nil
      assert session.discord_event_description == nil
      assert session.discord_event_location == nil
      assert session.discord_event_ends_at == nil
    end
  end

  test "an up-to-date session isn't sent again", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    assert :ok = run(ctx, session)
    refute_received {:discord, _, _, _}
  end

  test "an event that has begun isn't given a new start", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    start_now(session)
    Scheduling.update_session!(session, %{title: "Renamed"}, tenant: ctx.guild, authorize?: false)

    assert :ok = run(ctx, session)
    assert_received {:discord, :patch, ["guilds" | _], event}
    refute Map.has_key?(event, "scheduled_start_time")
  end

  test "cancelling cancels the event and takes the buttons away", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    cancel(ctx, session)

    assert :ok = run(ctx, session)
    assert_received {:discord, :patch, ["guilds" | _], %{"status" => 4}}
    assert_received {:discord, :patch, ["channels" | _], %{"components" => []}}
  end

  test "cancelling a session that has begun completes the event", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    session |> start_now() |> then(&cancel(ctx, &1))

    assert :ok = run(ctx, session)
    assert_received {:discord, :patch, ["guilds" | _], %{"status" => 3}}
  end

  test "a cancelled session's event is only cancelled once", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    cancel(ctx, session)
    assert :ok = run(ctx, session)
    flush()

    Session
    |> Ash.get!(session.id, tenant: ctx.guild, authorize?: false)
    |> Ash.Changeset.for_update(:request_sync, %{}, tenant: ctx.guild, authorize?: false)
    |> Ash.update!()

    assert :ok = run(ctx, session)
    refute_received {:discord, _, ["guilds" | _], _}
  end

  test "a session cancelled before it was ever posted stays off Discord", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    cancel(ctx, session)
    discord_works()

    assert :ok = run(ctx, session)
    refute_received {:discord, _, _, _}
    refute reload(ctx, session).needs_discord_sync?
  end

  test "completing takes the buttons away and leaves the event alone", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Scheduling.complete_session!(session, tenant: ctx.guild, authorize?: false)

    assert :ok = run(ctx, session)
    assert_received {:discord, :patch, ["channels" | _], %{"components" => []}}
    refute_received {:discord, _, ["guilds" | _], _}
  end

  test "a deleted message is made again", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Scheduling.update_session!(session, %{title: "Renamed"}, tenant: ctx.guild, authorize?: false)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, ["channels" | _], _ -> {404, %{"code" => 10_008}}
      :patch, ["guilds" | _], _ -> {200, %{}}
      :post, ["channels" | _], _ -> {200, %{"id" => "601"}}
    end)

    assert :ok = run(ctx, session)
    assert %{discord_message_id: 601, needs_discord_sync?: false} = reload(ctx, session)
  end

  test "a session whose event was deleted is cancelled, not given a new event", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Scheduling.join_session!(session.id, actor: ctx.host, tenant: ctx.guild)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, ["guilds" | _], _ -> {404, %{"code" => 10_070}}
      :patch, ["channels" | _], _ -> {200, %{}}
    end)

    assert :ok = run(ctx, session)
    refute_received {:discord, :post, _, _}
    assert_received {:discord, :patch, ["channels" | _], %{"components" => []}}

    assert %{status: :cancelled, discord_event_id: nil, needs_discord_sync?: false} =
             reload(ctx, session)
  end

  test "another kind of 404 cancels nothing", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Scheduling.update_session!(session, %{title: "X"}, tenant: ctx.guild, authorize?: false)
    stub_rest(fn _, _, _ -> {404, %{"code" => 10_004, "message" => "Unknown Guild"}} end)

    capture_log(fn -> run(ctx, session) end)
    assert %{status: :scheduled, discord_event_id: 500} = reload(ctx, session)
  end

  test "an event that had begun may be gone without cancelling the session", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host)) |> start_now()
    Scheduling.update_session!(session, %{title: "X"}, tenant: ctx.guild, authorize?: false)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, ["guilds" | _], _ -> {404, %{"code" => 10_070}}
      :patch, ["channels" | _], _ -> {200, %{}}
    end)

    assert :ok = run(ctx, session)
    refute_received {:discord, :post, _, _}
    assert %{status: :scheduled, discord_event_id: nil} = reload(ctx, session)
  end

  test "postponing a session that has begun ends its event and makes a new one", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host)) |> start_now()

    Scheduling.update_session!(
      session,
      %{starts_at_local: local_in(3, 18), ends_at_local: local_in(3, 23)},
      actor: ctx.host,
      tenant: ctx.guild,
      authorize?: false
    )

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, _, _ -> {200, %{}}
      :post, ["guilds" | _], _ -> {200, %{"id" => "501"}}
    end)

    assert :ok = run(ctx, session)
    assert_received {:discord, :patch, ["guilds", _, _, "500"], %{"status" => 3}}
    assert %{discord_event_id: 501, status: :scheduled} = reload(ctx, session)
  end

  test "a retry after a failed message doesn't make a second event", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["guilds" | _], _ -> {200, %{"id" => "500"}}
      :post, ["channels" | _], _ -> {500, %{}}
    end)

    assert {:error, %TableTime.Discord.Error{kind: :retry}} = run(ctx, session)
    assert reload(ctx, session).needs_discord_sync?
    flush()

    discord_works()
    assert :ok = run(ctx, session)
    refute_received {:discord, :post, ["guilds" | _], _}
  end

  test "a retried message keeps its nonce, even if the session has changed", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["guilds" | _], _ -> {200, %{"id" => "500"}}
      :patch, ["guilds" | _], _ -> {200, %{}}
      :post, ["channels" | _], _ -> {500, %{}}
    end)

    run(ctx, session)
    Scheduling.update_session!(session, %{title: "X"}, tenant: ctx.guild, authorize?: false)
    run(ctx, session)

    assert_received {:discord, :post, ["channels" | _], %{"nonce" => nonce}}
    assert_received {:discord, :post, ["channels" | _], %{"nonce" => ^nonce}}
  end

  test "a message posted again after being deleted has a new nonce", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    discord_works()
    run(ctx, session)
    assert_received {:discord, :post, ["channels" | _], %{"nonce" => first}}

    Scheduling.update_session!(session, %{title: "X"}, tenant: ctx.guild, authorize?: false)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :patch, ["channels" | _], _ -> {404, %{}}
      :patch, _, _ -> {200, %{}}
      :post, _, _ -> {200, %{"id" => "601"}}
    end)

    run(ctx, session)
    assert_received {:discord, :post, ["channels" | _], %{"nonce" => second}}
    assert first != second
  end

  test "a rate limit snoozes", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    stub_rest(fn _, _, _ -> {429, %{"retry_after" => 3}} end)

    assert {:snooze, 3} = run(ctx, session)
  end

  test "at the server's event limit the message is still posted", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ -> {200, %{}}
      :post, ["guilds" | _], _ -> {400, %{"code" => 30_038, "message" => "Maximum events"}}
      :post, ["channels" | _], _ -> {200, %{"id" => "600"}}
    end)

    assert capture_log(fn -> assert :ok = run(ctx, session) end) =~ "Maximum events"
    assert %{discord_event_id: nil, discord_message_id: 600} = reload(ctx, session)
  end

  test "without access to the channel it gives up until the next setup", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ ->
        {200, %{}}

      :post, ["guilds" | _], _ ->
        {200, %{"id" => "500"}}

      :post, ["channels", "700" | _], _ ->
        {403, %{"code" => 50_001, "message" => "Missing Access"}}

      :post, ["channels", "701" | _], _ ->
        {200, %{"id" => "600"}}

      :patch, _, _ ->
        {200, %{}}
    end)

    assert capture_log(fn -> assert :ok = run(ctx, session) end) =~ "Missing Access"
    refute reload(ctx, session).needs_discord_sync?

    Scheduling.setup_guild!(
      ctx.guild,
      %{booking_channel_id: 701, default_timezone: "Etc/UTC"},
      authorize?: false
    )

    assert :ok = run(ctx, session)
    assert %{discord_message_id: 600, discord_channel_id: 701} = reload(ctx, session)
  end

  test "an edit made while syncing is synced next time", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    guild = ctx.guild

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ ->
        {200, %{}}

      :post, ["guilds" | _], _ ->
        Scheduling.update_session!(session, %{title: "Meanwhile"},
          tenant: guild,
          authorize?: false
        )

        {200, %{"id" => "500"}}

      :post, _, _ ->
        {200, %{"id" => "600"}}
    end)

    assert :ok = run(ctx, session)
    assert reload(ctx, session).needs_discord_sync?
  end

  test "guilds that aren't set up, or lost the bot, are left alone", ctx do
    discord_works()

    plain = guild_fixture()
    session = session_fixture(plain, member_fixture(plain))
    assert :ok = SessionSync.run(session.id, plain.id)

    session = session_fixture(ctx.guild, ctx.host)
    Scheduling.deactivate_guild!(ctx.guild, authorize?: false)
    assert :ok = run(ctx, session)

    refute_received {:discord, _, _, _}
  end

  describe "the trigger" do
    test "syncs every guild's sessions to its own channel", ctx do
      other = set_up_guild_fixture(%{booking_channel_id: 800})
      mine = session_fixture(ctx.guild, ctx.host)
      theirs = session_fixture(other, member_fixture(other))
      discord_works()

      AshOban.Test.schedule_and_run_triggers({Session, :sync_discord})

      assert %{discord_channel_id: 700, needs_discord_sync?: false} = reload(ctx, mine)
      assert %{discord_channel_id: 800} = reload(%{guild: other}, theirs)
    end

    test "is run by changes, once for a burst", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      Scheduling.update_session!(session, %{title: "A"}, actor: ctx.host, tenant: ctx.guild)
      Scheduling.join_session!(session.id, actor: ctx.host, tenant: ctx.guild)

      assert [_] = jobs(session)
    end

    test "snoozes on a rate limit", ctx do
      session_fixture(ctx.guild, ctx.host)
      stub_rest(fn _, _, _ -> {429, %{"retry_after" => 3}} end)

      # Setting the guild up asked for a catch-up, which would be drained too.
      TableTime.Repo.delete_all(from j in Oban.Job, where: like(j.worker, "%CatchUpEvents%"))

      assert %{snoozed: 1} = AshOban.Test.schedule_and_run_triggers({Session, :sync_discord})
    end
  end

  test "sessions are completed when they end", ctx do
    over = session_fixture(ctx.guild, ctx.host)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Ash.Seed.update!(over, %{
      starts_at: DateTime.add(now, -7200),
      ends_at: DateTime.add(now, -60)
    })

    ahead = session_fixture(ctx.guild, ctx.host)

    AshOban.Test.schedule_and_run_triggers({Session, :complete})

    assert reload(ctx, over).status == :completed
    assert reload(ctx, over).needs_discord_sync?
    assert reload(ctx, ahead).status == :scheduled
  end

  # A killed job holds back its session's next ones until it's rescued.
  test "jobs of a node that was killed are rescued within minutes" do
    assert {minutes, :minutes} =
             Application.fetch_env!(:table_time, Oban)[:lifeline][:rescue_after]

    assert minutes <= 10
  end

  test "each role can run with only its own queues" do
    for queues <- [[default: 10], [discord: 5]] do
      base = Keyword.put(Application.fetch_env!(:table_time, Oban), :queues, queues)
      assert TableTime.Application.oban_config(base)[:queues] == queues
    end
  end

  defp jobs(session) do
    import Ecto.Query

    Repo.all(from j in Oban.Job, where: j.queue == "discord")
    |> Enum.filter(&(&1.args["primary_key"]["id"] == session.id))
  end

  describe "editing a venue" do
    defp edit_venue(ctx, session, attrs) do
      [venue] =
        for v <- Scheduling.list_venues!(tenant: ctx.guild, authorize?: false),
            v.id == session.venue_id,
            do: v

      Scheduling.update_venue!(venue, attrs, tenant: ctx.guild, authorize?: false)
    end

    test "updates its upcoming sessions", ctx do
      session = synced(ctx, session_fixture(ctx.guild, ctx.host))
      elsewhere = synced(ctx, session_fixture(ctx.guild, ctx.host))

      edit_venue(ctx, session, %{name: "Bar", address: "Main St 1"})

      assert reload(ctx, session).needs_discord_sync?
      refute reload(ctx, elsewhere).needs_discord_sync?

      discord_works()
      assert :ok = run(ctx, session)

      assert_received {:discord, :patch, ["guilds", _, "scheduled-events", _],
                       %{"entity_metadata" => %{"location" => "Bar, Main St 1"}}}
    end

    test "runs the sync right away", ctx do
      session = synced(ctx, session_fixture(ctx.guild, ctx.host))
      Repo.delete_all(Oban.Job)

      edit_venue(ctx, session, %{name: "Bar"})

      assert [%{worker: "TableTime.Scheduling.Session.SyncDiscord.Worker"}] = Repo.all(Oban.Job)
    end

    test "leaves alone those that are over or cancelled", ctx do
      over = synced(ctx, session_fixture(ctx.guild, ctx.host))
      TableTime.TimeTravel.ended(over, 1)
      cancel(ctx, cancelled = session_fixture(ctx.guild, ctx.host, %{venue_id: over.venue_id}))
      cancelled = synced(ctx, cancelled)

      edit_venue(ctx, over, %{name: "Bar"})

      refute reload(ctx, over).needs_discord_sync?
      refute reload(ctx, cancelled).needs_discord_sync?
    end

    test "that changes nothing syncs nothing", ctx do
      session = synced(ctx, session_fixture(ctx.guild, ctx.host))
      edit_venue(ctx, session, %{name: "Game café"})
      refute reload(ctx, session).needs_discord_sync?
    end
  end
end
