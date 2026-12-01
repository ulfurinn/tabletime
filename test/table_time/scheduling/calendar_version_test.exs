defmodule TableTime.Scheduling.CalendarVersionTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling
  alias TableTime.TimeTravel

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    venue = venue_fixture(guild, %{name: "Café", address: "Main St 1"})

    session =
      session_fixture(guild, host, %{
        venue_id: venue.id,
        description: "Notes",
        planned_games: ["Azul"]
      })

    %{
      guild: guild,
      host: host,
      venue: venue,
      session: session,
      opts: [tenant: guild, authorize?: false]
    }
  end

  defp sequence(ctx, session \\ nil) do
    Scheduling.get_session!((session || ctx.session).id, ctx.opts).calendar_sequence
  end

  test "starts at 0", ctx do
    assert sequence(ctx) == 0
    assert %DateTime{} = ctx.session.calendar_changed_at
  end

  describe "editing" do
    test "what calendars show counts", ctx do
      other = venue_fixture(ctx.guild, %{name: "Club"})

      edits = [
        %{title: "New"},
        %{description: "New"},
        %{planned_games: ["Catan"]},
        %{starts_at_local: local_in(7, 17)},
        %{ends_at_local: local_in(7, 22)},
        %{venue_id: other.id}
      ]

      for attrs <- edits do
        session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
        Scheduling.update_session!(session, attrs, ctx.opts)
        assert {attrs, sequence(ctx, session)} == {attrs, 1}
      end
    end

    test "records when", ctx do
      TimeTravel.set(ctx.session, calendar_changed_at: ~U[2020-01-01 00:00:00Z])
      Scheduling.update_session!(ctx.session, %{title: "New"}, ctx.opts)

      changed_at = Scheduling.get_session!(ctx.session.id, ctx.opts).calendar_changed_at
      assert DateTime.diff(DateTime.utc_now(), changed_at) in 0..60
    end

    test "resubmitting the same values doesn't count", ctx do
      Scheduling.update_session!(
        ctx.session,
        %{
          title: ctx.session.title,
          description: "Notes",
          planned_games: ["Azul"],
          starts_at_local: local_in(7, 18),
          ends_at_local: local_in(7, 23),
          venue_id: ctx.venue.id
        },
        ctx.opts
      )

      assert sequence(ctx) == 0
    end

    test "the capacity doesn't count", ctx do
      Scheduling.update_session!(ctx.session, %{capacity: 4}, ctx.opts)
      assert sequence(ctx) == 0
    end

    test "two edits from the same stale record count twice", ctx do
      Scheduling.update_session!(ctx.session, %{title: "One"}, ctx.opts)
      Scheduling.update_session!(ctx.session, %{title: "Two"}, ctx.opts)
      assert sequence(ctx) == 2
    end
  end

  test "people coming and going don't count", ctx do
    member = member_fixture(ctx.guild)
    opts = [actor: member, tenant: ctx.guild]
    participant = Scheduling.join_session!(ctx.session.id, opts)
    Scheduling.leave_session!(participant, opts)
    Scheduling.mark_interested!(ctx.session.id, opts)

    assert sequence(ctx) == 0
  end

  test "completing and Discord's IDs don't count", ctx do
    ctx.session
    |> Ash.Changeset.for_update(:record_discord_ids, %{discord_message_id: 1}, ctx.opts)
    |> Ash.update!()

    Scheduling.complete_session!(ctx.session, ctx.opts)
    assert sequence(ctx) == 0
  end

  test "cancelling counts", ctx do
    Scheduling.cancel_session!(ctx.session, ctx.opts)
    assert sequence(ctx) == 1
  end

  describe "venues" do
    test "merging counts", ctx do
      keeper = venue_fixture(ctx.guild, %{name: "Keeper"})
      Scheduling.merge_venue!(ctx.venue, keeper.id, ctx.opts)
      assert sequence(ctx) == 1
    end

    test "a new name or address counts", ctx do
      venue = Scheduling.update_venue!(ctx.venue, %{name: "Bar"}, ctx.opts)
      assert sequence(ctx) == 1
      Scheduling.update_venue!(venue, %{address: nil}, ctx.opts)
      assert sequence(ctx) == 2
    end

    test "a moderator's edit counts, and cancelled sessions too", ctx do
      Scheduling.cancel_session!(ctx.session, ctx.opts)
      moderator = member_fixture(ctx.guild, %{manage_events?: true})
      Scheduling.update_venue!(ctx.venue, %{name: "Bar"}, actor: moderator, tenant: ctx.guild)
      assert sequence(ctx) == 2
    end

    test "saving it unchanged doesn't count", ctx do
      Scheduling.update_venue!(ctx.venue, %{name: "Café", address: "Main St 1"}, ctx.opts)
      assert sequence(ctx) == 0
    end

    test "only its own sessions still in the feeds count", ctx do
      elsewhere = session_fixture(ctx.guild, ctx.host)
      old = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
      TimeTravel.ended(old, 31)
      recent = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
      TimeTravel.ended(recent, 29)

      Scheduling.update_venue!(ctx.venue, %{name: "Bar"}, ctx.opts)

      assert sequence(ctx, elsewhere) == 0
      assert sequence(ctx, old) == 0
      assert sequence(ctx, recent) == 1
    end
  end
end
