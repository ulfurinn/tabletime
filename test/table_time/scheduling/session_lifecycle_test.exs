defmodule TableTime.Scheduling.SessionLifecycleTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  setup do
    guild = guild_fixture(%{late_change_window_hours: 24})
    host = member_fixture(guild)
    %{guild: guild, host: host}
  end

  # Wall-clock time in UTC (the guild's default zone) `hours` from now.
  defp hours_from_now(hours) do
    NaiveDateTime.utc_now() |> NaiveDateTime.add(hours * 3600) |> NaiveDateTime.truncate(:second)
  end

  defp session_in(ctx, hours) do
    session_fixture(ctx.guild, ctx.host, %{
      starts_at_local: hours_from_now(hours),
      ends_at_local: hours_from_now(hours + 4)
    })
  end

  defp edit(ctx, session, attrs) do
    Scheduling.update_session!(session, attrs, tenant: ctx.guild, authorize?: false)
  end

  describe "status" do
    test "starts scheduled and needing a Discord sync", ctx do
      session = session_in(ctx, 48)

      assert session.status == :scheduled
      assert needs_sync?(ctx, session)
      refute session.late_change?
    end

    test "cancel and complete are final", ctx do
      cancelled =
        Scheduling.cancel_session!(session_in(ctx, 48), tenant: ctx.guild, authorize?: false)

      assert cancelled.status == :cancelled

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.complete_session(cancelled, tenant: ctx.guild, authorize?: false)

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.update_session(cancelled, %{title: "Again"},
                 tenant: ctx.guild,
                 authorize?: false
               )
    end

    test "cancelling records when", ctx do
      session = session_in(ctx, 48)
      assert session.cancelled_at == nil

      cancelled = Scheduling.cancel_session!(session, tenant: ctx.guild, authorize?: false)
      assert DateTime.diff(DateTime.utc_now(), cancelled.cancelled_at) in 0..5
    end

    test "upcoming lists scheduled sessions that haven't ended, soonest first", ctx do
      later = session_in(ctx, 72)
      sooner = session_in(ctx, 48)
      Scheduling.cancel_session!(session_in(ctx, 60), tenant: ctx.guild, authorize?: false)

      assert [sooner.id, later.id] ==
               Scheduling.list_upcoming_sessions!(tenant: ctx.guild, authorize?: false)
               |> Enum.map(& &1.id)
    end
  end

  describe "late changes" do
    test "moving the time inside the window is late", ctx do
      session = session_in(ctx, 12)
      assert edit(ctx, session, %{starts_at_local: hours_from_now(13)}).late_change?
    end

    test "moving the time outside the window isn't", ctx do
      session = session_in(ctx, 48)
      refute edit(ctx, session, %{starts_at_local: hours_from_now(47)}).late_change?
    end

    test "moving a distant session into the window is late", ctx do
      session = session_in(ctx, 96)

      assert edit(ctx, session, %{
               starts_at_local: hours_from_now(6),
               ends_at_local: hours_from_now(10)
             }).late_change?
    end

    test "changing the venue inside the window is late", ctx do
      session = session_in(ctx, 12)
      assert edit(ctx, session, %{venue_id: venue_fixture(ctx.guild).id}).late_change?
    end

    test "other edits inside the window aren't late", ctx do
      session = session_in(ctx, 12)
      refute edit(ctx, session, %{title: "Renamed", venue_id: session.venue_id}).late_change?
    end

    test "cancelling inside the window is late", ctx do
      session = session_in(ctx, 12)

      assert Scheduling.cancel_session!(session, tenant: ctx.guild, authorize?: false).late_change?
    end

    test "cancelling outside the window isn't", ctx do
      session = session_in(ctx, 48)

      refute Scheduling.cancel_session!(session, tenant: ctx.guild, authorize?: false).late_change?
    end
  end

  describe "Discord sync" do
    test "every change marks the session for sync, and mark_synced clears it", ctx do
      session = session_in(ctx, 48)
      synced = mark_synced(ctx, session, session.sync_version)

      refute needs_sync?(ctx, synced)
      assert needs_sync?(ctx, edit(ctx, synced, %{title: "Renamed"}))
    end

    test "an edit made during a sync still needs one afterwards", ctx do
      session = session_in(ctx, 48)
      edit(ctx, session, %{title: "Renamed meanwhile"})

      assert needs_sync?(ctx, mark_synced(ctx, session, session.sync_version))
    end

    test "record_discord_ids keeps the Discord copies without clearing the marker", ctx do
      session = session_in(ctx, 48)

      session =
        internal(ctx, session, :record_discord_ids, %{
          discord_event_id: 1,
          discord_message_id: 2,
          discord_channel_id: 3
        })

      assert %{discord_event_id: 1, discord_message_id: 2, discord_channel_id: 3} = session
      assert needs_sync?(ctx, session)
    end
  end

  describe "late announcements" do
    test "a late change stays pending through later edits", ctx do
      session = session_in(ctx, 12)
      refute session.late_announcement_pending?

      moved = edit(ctx, session, %{starts_at_local: hours_from_now(13)})
      assert moved.late_announcement_pending?

      renamed = edit(ctx, moved, %{title: "Renamed"})
      refute renamed.late_change?
      assert renamed.late_announcement_pending?
    end

    test "creating sets the baseline", ctx do
      session = session_in(ctx, 12)

      assert session.announced_starts_at == session.starts_at
      assert session.announced_ends_at == session.ends_at
      assert session.announced_venue_id == session.venue_id
      assert session.announced_status == :scheduled
    end

    test "changes leave the baseline alone", ctx do
      session = session_in(ctx, 12)
      moved = edit(ctx, session, %{starts_at_local: hours_from_now(13)})

      assert moved.announced_starts_at == session.starts_at
    end

    test "mark_announced moves the baseline and clears the pending flag", ctx do
      session = session_in(ctx, 12)
      moved = edit(ctx, session, %{starts_at_local: hours_from_now(13)})
      announced = mark_announced(ctx, moved)

      assert announced.announced_starts_at == moved.starts_at
      refute announced.late_announcement_pending?
    end

    test "mark_announced keeps a late change made meanwhile pending", ctx do
      session = session_in(ctx, 12)
      first = edit(ctx, session, %{starts_at_local: hours_from_now(13)})
      edit(ctx, first, %{ends_at_local: hours_from_now(18)})

      assert mark_announced(ctx, first).late_announcement_pending?
    end
  end

  defp needs_sync?(ctx, session) do
    Ash.load!(session, :needs_discord_sync?, tenant: ctx.guild, authorize?: false).needs_discord_sync?
  end

  defp internal(ctx, session, action, params) do
    session
    |> Ash.Changeset.for_update(action, params, tenant: ctx.guild, authorize?: false)
    |> Ash.update!()
  end

  defp mark_synced(ctx, session, version),
    do: internal(ctx, session, :mark_synced, %{version: version})

  defp mark_announced(ctx, session) do
    internal(ctx, session, :mark_announced, %{
      version: session.sync_version,
      starts_at: session.starts_at,
      ends_at: session.ends_at,
      venue_id: session.venue_id,
      status: session.status
    })
  end
end
