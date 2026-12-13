defmodule TableTime.Discord.TwoWaySyncTest do
  use TableTime.DataCase, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Discord.Payloads
  alias TableTime.Discord.SessionSync
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  # A Discord that keeps the one event, 500, as it was last sent or edited.
  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    discord = start_supervised!({Agent, fn -> %{event: nil, refuse?: false, meanwhile: %{}} end})

    stub_rest(fn
      :post, ["guilds", _, "scheduled-events"], body ->
        event = Map.merge(body, %{"id" => "500", "status" => 1})
        Agent.update(discord, &%{&1 | event: event})
        {200, event}

      :get, ["guilds", _, "scheduled-events", "500"], _ ->
        case Agent.get(discord, & &1.event) do
          nil -> {404, %{"code" => 10_070}}
          event -> {200, event}
        end

      :patch, ["guilds", _, "scheduled-events", "500"], body ->
        if Agent.get(discord, & &1.refuse?) do
          {403, %{"code" => 50_013, "message" => "Missing Permissions"}}
        else
          # Someone may edit it between our read and our write.
          event =
            Agent.get_and_update(discord, fn state ->
              {_, state} = edited(%{state | meanwhile: %{}}, state.meanwhile)
              edited(state, body)
            end)

          {200, event}
        end

      :post, ["channels", _, "messages", _, "threads"], _ ->
        {200, %{}}

      :post, ["channels", _, "messages"], _ ->
        {200, %{"id" => "600"}}

      :patch, ["channels" | _], _ ->
        {200, %{}}
    end)

    %{guild: guild, host: member_fixture(guild), discord: discord}
  end

  defp edited(state, changes) do
    event = Map.merge(state.event, changes)
    {event, %{state | event: event}}
  end

  # Someone edits the event on Discord, and the bot hears of it.
  defp edit_on_discord(ctx, session, changes) do
    Agent.update(ctx.discord, &elem(edited(&1, changes), 1))
    request_sync(ctx, session)
  end

  defp request_sync(ctx, session) do
    session
    |> Ash.Changeset.for_update(:request_sync, %{}, tenant: ctx.guild, authorize?: false)
    |> Ash.update!()
  end

  defp run(ctx, session), do: SessionSync.run(session.id, ctx.guild.id)

  defp reload(ctx, session) do
    Scheduling.get_session!(session.id,
      tenant: ctx.guild,
      authorize?: false,
      load: [:needs_discord_sync?, :venue]
    )
  end

  defp synced(ctx, session) do
    assert :ok = run(ctx, session)
    flush()
    reload(ctx, session)
  end

  defp flush do
    receive do
      {:discord, _, _, _} -> flush()
      {:discord_authorization, _} -> flush()
    after
      0 -> :ok
    end
  end

  defp event_patches do
    receive do
      {:discord, :patch, ["guilds", _, "scheduled-events", _], body} -> [body | event_patches()]
      {:discord, _, _, _} -> event_patches()
      {:discord_authorization, _} -> event_patches()
    after
      0 -> []
    end
  end

  defp iso(time), do: DateTime.to_iso8601(time)

  test "a name changed on Discord is taken", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    edit_on_discord(ctx, session, %{"name" => "Friday games"})

    assert :ok = run(ctx, session)

    session = reload(ctx, session)
    assert session.title == "Friday games"
    refute session.needs_discord_sync?
    assert Enum.all?(event_patches(), &(not Map.has_key?(&1, "name")))
  end

  test "a description changed on Discord is taken without our link", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    url = Payloads.url(session, ctx.guild)
    edit_on_discord(ctx, session, %{"description" => "#{url}\n\nBring snacks"})

    assert :ok = run(ctx, session)
    assert reload(ctx, session).description == "Bring snacks"
  end

  test "a location changed on Discord finds or makes the venue", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    edit_on_discord(ctx, session, %{"entity_metadata" => %{"location" => "Anna's place"}})

    assert :ok = run(ctx, session)
    assert reload(ctx, session).venue.name == "Anna's place"
  end

  test "times changed on Discord are taken", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    starts_at = DateTime.add(session.starts_at, 3600)
    ends_at = DateTime.add(session.ends_at, 3600)

    edit_on_discord(ctx, session, %{
      "scheduled_start_time" => iso(starts_at),
      "scheduled_end_time" => iso(ends_at)
    })

    assert :ok = run(ctx, session)
    session = reload(ctx, session)
    assert session.starts_at == starts_at
    assert session.ends_at == ends_at
  end

  test "when both renamed it, ours is sent", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Scheduling.update_session!(session, %{title: "Ours"}, tenant: ctx.guild, authorize?: false)
    edit_on_discord(ctx, session, %{"name" => "Theirs"})

    assert :ok = run(ctx, session)
    assert reload(ctx, session).title == "Ours"
    assert [%{"name" => "Ours"}] = event_patches()
  end

  test "an event as we left it isn't sent again", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    request_sync(ctx, session)

    assert :ok = run(ctx, session)
    assert event_patches() == []
  end

  test "a late change made on Discord is announced to the host too", ctx do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second) |> Map.put(:second, 0)

    session =
      synced(
        ctx,
        session_fixture(ctx.guild, ctx.host, %{
          starts_at_local: NaiveDateTime.add(now, 10 * 3600),
          ends_at_local: NaiveDateTime.add(now, 14 * 3600)
        })
      )

    edit_on_discord(ctx, session, %{
      "scheduled_start_time" => iso(DateTime.add(session.starts_at, 3600)),
      "scheduled_end_time" => iso(DateTime.add(session.ends_at, 3600))
    })

    assert :ok = run(ctx, session)

    mention = "<@#{ctx.host.discord_id}>"
    assert_received {:discord, :post, ["channels", "600", "messages"], %{"content" => content}}
    assert content =~ mention
  end

  test "a move made on Discord while the day is voted on is put back", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    date_poll_fixture(ctx.guild, ctx.host, session, [
      Date.add(Date.utc_today(), 8),
      Date.add(Date.utc_today(), 9)
    ])

    session = synced(ctx, session)

    edit_on_discord(ctx, session, %{
      "scheduled_start_time" => iso(DateTime.add(session.starts_at, 3600)),
      "scheduled_end_time" => iso(DateTime.add(session.ends_at, 3600))
    })

    log = capture_log(fn -> assert :ok = run(ctx, session) end)

    assert log =~ "Discord"
    assert reload(ctx, session).starts_at == session.starts_at
    starts = iso(session.starts_at)
    assert [%{"scheduled_start_time" => ^starts}] = event_patches()
  end

  test "an end before the start is put back", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    edit_on_discord(ctx, session, %{
      "scheduled_end_time" => iso(DateTime.add(session.starts_at, -3600))
    })

    capture_log(fn -> assert :ok = run(ctx, session) end)

    assert reload(ctx, session).ends_at == session.ends_at
    ends = iso(session.ends_at)
    assert [%{"scheduled_end_time" => ^ends}] = event_patches()
  end

  test "a series' night edited on Discord leaves the series", ctx do
    series = series_fixture(ctx.guild, ctx.host)

    [night | _] =
      Session
      |> Ash.Query.filter(series_id == ^series.id)
      |> Ash.Query.sort(starts_at: :asc)
      |> Ash.read!(tenant: ctx.guild, authorize?: false)

    night = synced(ctx, night)
    edit_on_discord(ctx, night, %{"name" => "Special night"})

    assert :ok = run(ctx, night)
    assert reload(ctx, night).detached?
  end

  test "a begun event's start is neither taken nor sent", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    starts_at =
      DateTime.utc_now() |> DateTime.truncate(:second) |> Map.put(:second, 0) |> DateTime.add(-60)

    session =
      Ash.Seed.update!(session, %{starts_at: starts_at, discord_event_starts_at: starts_at})

    Agent.update(ctx.discord, &elem(edited(&1, %{"scheduled_start_time" => iso(starts_at)}), 1))

    edit_on_discord(ctx, session, %{
      "name" => "Renamed",
      "scheduled_start_time" => iso(DateTime.add(starts_at, -3600))
    })

    assert :ok = run(ctx, session)
    session = reload(ctx, session)
    assert session.title == "Renamed"
    assert session.starts_at == starts_at
    assert Enum.all?(event_patches(), &(not Map.has_key?(&1, "scheduled_start_time")))
  end

  test "an event turned into a voice event is put back in person", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    edit_on_discord(ctx, session, %{
      "entity_type" => 2,
      "entity_metadata" => nil,
      "channel_id" => "9"
    })

    assert :ok = run(ctx, session)
    assert [%{"entity_type" => 3, "entity_metadata" => %{"location" => _}}] = event_patches()
  end

  test "after a refused change, an edit on Discord is still taken", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))
    Agent.update(ctx.discord, &%{&1 | refuse?: true})
    Scheduling.update_session!(session, %{title: "Ours"}, tenant: ctx.guild, authorize?: false)
    capture_log(fn -> assert :ok = run(ctx, session) end)

    edit_on_discord(ctx, session, %{"description" => "Bring snacks"})
    capture_log(fn -> assert :ok = run(ctx, session) end)

    session = reload(ctx, session)
    assert session.title == "Ours"
    assert session.description == "Bring snacks"
  end

  test "a rename made on Discord during our write is taken next time", ctx do
    session = synced(ctx, session_fixture(ctx.guild, ctx.host))

    Scheduling.update_session!(session, %{description: "Ours"},
      tenant: ctx.guild,
      authorize?: false
    )

    Agent.update(ctx.discord, &%{&1 | meanwhile: %{"name" => "Theirs"}})

    assert :ok = run(ctx, session)
    request_sync(ctx, session)
    assert :ok = run(ctx, session)

    assert reload(ctx, session).title == "Theirs"
  end

  test "a rename made on Discord is taken even when its move isn't", ctx do
    session = session_fixture(ctx.guild, ctx.host)

    date_poll_fixture(ctx.guild, ctx.host, session, [
      Date.add(Date.utc_today(), 8),
      Date.add(Date.utc_today(), 9)
    ])

    session = synced(ctx, session)

    edit_on_discord(ctx, session, %{
      "name" => "Theirs",
      "scheduled_start_time" => iso(DateTime.add(session.starts_at, 3600)),
      "scheduled_end_time" => iso(DateTime.add(session.ends_at, 3600))
    })

    capture_log(fn -> assert :ok = run(ctx, session) end)

    session = reload(ctx, session)
    assert session.title == "Theirs"
    assert [%{"name" => "Theirs" <> _}] = event_patches()
  end
end
