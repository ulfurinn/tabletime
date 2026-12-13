defmodule TableTime.Scheduling.UndecidedSessionTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Stockholm"})
    host = member_fixture(guild)
    %{guild: guild, host: host, venue: venue_fixture(guild)}
  end

  defp days(offsets), do: Enum.map(offsets, &Date.add(Date.utc_today(), &1))

  defp book(ctx, overrides \\ %{}) do
    Scheduling.book_undecided(
      Enum.into(overrides, %{
        title: "Game night",
        venue_id: ctx.venue.id,
        dates: days([9, 5, 6]),
        start_time: ~T[18:00:00],
        end_time: ~T[23:00:00]
      }),
      actor: ctx.host,
      tenant: ctx.guild
    )
  end

  test "books a tentative session on the earliest day with an open poll", ctx do
    assert {:ok, session} = book(ctx)

    assert session.tentative?
    assert session.host_id == ctx.host.id

    starts_local = DateTime.shift_zone!(session.starts_at, "Europe/Stockholm")
    assert DateTime.to_date(starts_local) == Date.add(Date.utc_today(), 5)
    assert DateTime.to_time(starts_local) == ~T[18:00:00]

    poll = Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)
    assert Enum.map(poll.options, & &1.date) == days([5, 6, 9])

    assert Ash.load!(session, :day_pending?, tenant: ctx.guild, authorize?: false).day_pending?
  end

  test "an end before the start is after midnight", ctx do
    {:ok, session} = book(ctx, %{start_time: ~T[20:00:00], end_time: ~T[01:00:00]})

    assert DateTime.diff(session.ends_at, session.starts_at, :hour) == 5
  end

  test "the days are checked like a poll's", ctx do
    assert {:error, %Ash.Error.Invalid{}} = book(ctx, %{dates: days([5])})
    assert {:error, %Ash.Error.Invalid{}} = book(ctx, %{dates: days([-2, 5])})
    assert Scheduling.list_sessions!(tenant: ctx.guild, authorize?: false) == []
  end

  test "a tentative session isn't Discord-visible", ctx do
    {:ok, session} = book(ctx)

    session = Ash.load!(session, :discord_visible?, tenant: ctx.guild, authorize?: false)
    refute session.discord_visible?
  end

  test "moving a session with an open poll is refused", ctx do
    {:ok, session} = book(ctx)

    assert {:error, %Ash.Error.Invalid{} = error} =
             Scheduling.update_session(session, %{starts_at_local: local_in(12, 18)},
               actor: ctx.host,
               tenant: ctx.guild
             )

    assert Exception.message(error) =~ "can't change while the day is being voted on"
  end

  test "other edits to a session with an open poll are fine", ctx do
    {:ok, session} = book(ctx)

    assert {:ok, session} =
             Scheduling.update_session(session, %{title: "Renamed"},
               actor: ctx.host,
               tenant: ctx.guild
             )

    assert session.title == "Renamed"
  end

  # The poll ended without a day: `:abandon` is what the deadline job does.
  defp undecided(ctx) do
    {:ok, session} = book(ctx)

    Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)
    |> Ash.Changeset.for_update(:abandon, %{}, tenant: ctx.guild, authorize?: false)
    |> Ash.update!()

    Ash.reload!(session, authorize?: false)
  end

  defp shown(session),
    do: Ash.load!(session, [:discord_visible?, :in_feeds?], authorize?: false)

  @tag :capture_log
  test "a session whose poll decided nothing is given a day by an edit", ctx do
    session = undecided(ctx)

    assert {:ok, renamed} =
             Scheduling.update_session(session, %{title: "Renamed"},
               actor: ctx.host,
               tenant: ctx.guild
             )

    assert renamed.tentative?

    assert {:ok, given} =
             Scheduling.update_session(
               renamed,
               %{starts_at_local: local_in(8, 18), ends_at_local: local_in(8, 23)},
               actor: ctx.host,
               tenant: ctx.guild
             )

    refute given.tentative?
    assert %{discord_visible?: true, in_feeds?: true} = shown(given)
  end

  test "an edit doesn't give a day while one is being voted on", ctx do
    {:ok, session} = book(ctx)
    local = DateTime.shift_zone!(session.starts_at, session.timezone) |> DateTime.to_naive()

    # The same times: nothing moves, so the edit itself is allowed.
    assert {:ok, renamed} =
             Scheduling.update_session(
               session,
               %{title: "Renamed", starts_at_local: local},
               actor: ctx.host,
               tenant: ctx.guild
             )

    assert renamed.tentative?
  end
end
