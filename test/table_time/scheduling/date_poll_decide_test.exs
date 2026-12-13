defmodule TableTime.Scheduling.DatePollDecideTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.{DatePoll, Participant, Session}
  alias TableTime.TimeTravel

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    session = session_fixture(guild, host)
    %{guild: guild, host: host, session: session}
  end

  defp days(offsets), do: Enum.map(offsets, &Date.add(Date.utc_today(), &1))

  defp options(ctx, poll) do
    poll
    |> Ash.load!([options: [:starts_at, :ends_at]], tenant: ctx.guild, authorize?: false)
    |> Map.fetch!(:options)
  end

  defp vote(ctx, option, voters) do
    for voter <- voters do
      {:ok, :voted} = Scheduling.toggle_day_vote(option.id, actor: voter, tenant: ctx.guild)
    end
  end

  defp decide(ctx, poll, option, actor \\ nil) do
    Scheduling.decide_date_poll(poll, %{option_id: option && option.id},
      actor: actor || ctx.host,
      tenant: ctx.guild
    )
  end

  defp reload(ctx, record),
    do: Ash.get!(record.__struct__, record.id, tenant: ctx.guild, authorize?: false)

  defp going(ctx, session) do
    Participant
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
    |> MapSet.new(& &1.user_id)
  end

  defp close_now(poll) do
    TimeTravel.set(poll, closes_at: DateTime.add(DateTime.utc_now(), -60))
    AshOban.Test.schedule_and_run_triggers({DatePoll, :close})
  end

  defp members(ctx, n), do: for(_ <- 1..n, do: member_fixture(ctx.guild))

  test "the organiser decides on a day", ctx do
    {:ok, session} =
      Scheduling.book_undecided(
        %{
          title: "Game night",
          venue_id: venue_fixture(ctx.guild).id,
          dates: days([5, 6]),
          start_time: ~T[18:00:00],
          end_time: ~T[23:00:00]
        },
        actor: ctx.host,
        tenant: ctx.guild
      )

    poll = Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)
    [_, later] = options(ctx, poll)

    assert {:ok, decided} = decide(ctx, poll, later)
    assert decided.status == :decided
    assert decided.decided_option_id == later.id
    assert decided.sync_version > poll.sync_version

    moved = reload(ctx, session)
    assert moved.starts_at == later.starts_at
    assert moved.ends_at == later.ends_at
    assert moved.announced_starts_at == later.starts_at
    refute moved.tentative?
    refute moved.late_change?
    assert moved.sync_version > session.sync_version
    assert moved.calendar_sequence > session.calendar_sequence

    refute Ash.load!(moved, :day_pending?, authorize?: false).day_pending?
  end

  test "the deadline picks the most votes", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6, 8]))
    [first, second, _] = options(ctx, poll)
    vote(ctx, first, members(ctx, 1))
    vote(ctx, second, members(ctx, 2))

    close_now(poll)

    assert reload(ctx, poll).status == :decided
    assert reload(ctx, poll).decided_option_id == second.id
    assert reload(ctx, ctx.session).starts_at == second.starts_at
  end

  test "a tie goes to the earliest day", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6, 8]))
    [_, second, third] = options(ctx, poll)
    vote(ctx, third, members(ctx, 1))
    vote(ctx, second, members(ctx, 1))

    assert {:ok, decided} = decide(ctx, poll, nil)
    assert decided.decided_option_id == second.id
  end

  test "no votes goes to the earliest day", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([8, 5, 6]))
    [first | _] = options(ctx, poll)

    # The scheduler's job and the poll's.
    assert %{success: 2, failure: 0} = close_now(poll)

    assert reload(ctx, poll).decided_option_id == first.id
    assert reload(ctx, ctx.session).starts_at == first.starts_at
  end

  test "a started day can't win; with none left the poll is cancelled", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, second] = options(ctx, poll)
    vote(ctx, first, members(ctx, 2))
    TimeTravel.set(first, date: Date.add(Date.utc_today(), -1))

    assert {:error, %Ash.Error.Invalid{} = error} = decide(ctx, poll, first)
    assert Exception.message(error) =~ ~r/option_id: That day has already started\.$/m
    assert {:ok, decided} = decide(ctx, poll, nil)
    assert decided.decided_option_id == second.id

    other = session_fixture(ctx.guild, ctx.host)
    poll = date_poll_fixture(ctx.guild, ctx.host, other, days([5, 6]))

    for {option, ago} <- Enum.zip(options(ctx, poll), [-2, -1]),
        do: TimeTravel.set(option, date: Date.add(Date.utc_today(), ago))

    close_now(poll)

    assert reload(ctx, poll).status == :cancelled
    assert reload(ctx, poll).decided_option_id == nil
    assert reload(ctx, other).starts_at == other.starts_at
    assert reload(ctx, other).status == :scheduled
  end

  test "voters for the winning day become going, others don't", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, second] = options(ctx, poll)
    [a, b, c] = members(ctx, 3)
    vote(ctx, first, [a, b])
    vote(ctx, second, [b, c])

    assert {:ok, _} = decide(ctx, poll, first)

    assert going(ctx, ctx.session) == MapSet.new([a.id, b.id])
  end

  test "voters beyond capacity aren't added", ctx do
    session = session_fixture(ctx.guild, ctx.host, %{capacity: 2})
    poll = date_poll_fixture(ctx.guild, ctx.host, session, days([5, 6]))
    [first, _] = options(ctx, poll)
    [a, b, c] = members(ctx, 3)
    vote(ctx, first, [a, b, c])

    assert {:ok, decided} = decide(ctx, poll, first)
    assert decided.status == :decided

    assert going(ctx, session) == MapSet.new([a.id, b.id])
  end

  test "a voter already going stays going", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, _] = options(ctx, poll)
    [a] = members(ctx, 1)
    Scheduling.join_session!(ctx.session.id, actor: a, tenant: ctx.guild)
    vote(ctx, first, [a])

    assert {:ok, _} = decide(ctx, poll, first)
    assert going(ctx, ctx.session) == MapSet.new([a.id])
  end

  test "a second decide does nothing", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, second] = options(ctx, poll)
    [a, b] = members(ctx, 2)
    vote(ctx, first, [a])
    vote(ctx, second, [b])

    assert {:ok, _} = decide(ctx, poll, first)
    session = reload(ctx, ctx.session)

    # The organiser again, from the same stale poll, and the deadline.
    assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} =
             decide(ctx, poll, second)

    close_now(poll)

    assert reload(ctx, poll).decided_option_id == first.id
    assert reload(ctx, ctx.session).starts_at == session.starts_at
    assert reload(ctx, ctx.session).sync_version == session.sync_version
    assert going(ctx, ctx.session) == MapSet.new([a.id])

    # A deadline job that runs anyway finds nothing to do.
    assert :ok = DatePoll.close(poll.id, ctx.guild.id)
  end

  test "a day not in the poll can't be decided on", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))

    other =
      date_poll_fixture(ctx.guild, ctx.host, session_fixture(ctx.guild, ctx.host), days([5, 6]))

    [foreign, _] = options(ctx, other)

    assert {:error, %Ash.Error.Invalid{} = error} = decide(ctx, poll, foreign)
    assert Exception.message(error) =~ ~r/option_id: That day isn't in the poll\.$/m
    assert reload(ctx, poll).status == :open
  end

  test "deciding a series night keeps its occurrence date", ctx do
    series = series_fixture(ctx.guild, ctx.host, %{default_host_id: ctx.host.id})

    [night | _] =
      Session
      |> Ash.Query.filter(series_id == ^series.id)
      |> Ash.Query.sort(occurrence_date: :asc)
      |> Ash.read!(tenant: ctx.guild, authorize?: false)

    poll =
      date_poll_fixture(ctx.guild, ctx.host, night, [
        night.occurrence_date,
        Date.add(night.occurrence_date, 1)
      ])

    [_, later] = options(ctx, poll)

    assert {:ok, _} = decide(ctx, poll, later)

    moved = reload(ctx, night)
    assert moved.starts_at == later.starts_at
    assert moved.occurrence_date == night.occurrence_date
    assert moved.series_id == series.id
  end

  @tag :capture_log
  test "a poll the deadline can't decide is cancelled, not retried for ever", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    # Left open on a session that can no longer be moved.
    TimeTravel.set(ctx.session, status: "completed")

    TimeTravel.set(poll, closes_at: DateTime.add(DateTime.utc_now(), -60))

    AshOban.Test.schedule_and_run_triggers({DatePoll, :close},
      with_scheduled: true,
      with_recursion: true,
      with_safety: true
    )

    cancelled = reload(ctx, poll)
    assert cancelled.status == :cancelled
    assert cancelled.sync_version > poll.sync_version
    assert going(ctx, ctx.session) == MapSet.new()

    # Only the scheduler's own job: no poll is due any more.
    assert %{success: 1, failure: 0} =
             AshOban.Test.schedule_and_run_triggers({DatePoll, :close})
  end

  test "a session with a decided poll can still be removed", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, _] = options(ctx, poll)
    assert {:ok, _} = decide(ctx, poll, first)

    # The poll and the day it was decided on point at each other.
    assert :ok =
             Ash.destroy(reload(ctx, ctx.session),
               action: :remove_occurrence,
               tenant: ctx.guild,
               authorize?: false
             )
  end

  test "the deadline closes a poll before its session starts", ctx do
    # Days after the session's own: the deadline still comes first.
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([8, 9]))
    assert DateTime.before?(poll.closes_at, ctx.session.starts_at)

    close_now(poll)

    assert reload(ctx, poll).status == :decided
  end

  # A safety net: the deadline normally closes the poll first.
  test "completing a session cancels a poll left open", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    TimeTravel.ended(ctx.session, 1)

    AshOban.Test.schedule_and_run_triggers({Session, :complete})

    assert reload(ctx, ctx.session).status == :completed
    assert reload(ctx, poll).status == :cancelled
  end

  test "cancelling a session cancels its poll", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))

    assert {:ok, _} = Scheduling.cancel_session(ctx.session, actor: ctx.host, tenant: ctx.guild)

    assert reload(ctx, poll).status == :cancelled
  end

  test "the organiser cancels a poll", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))

    assert {:ok, cancelled} =
             Scheduling.cancel_date_poll(poll, actor: ctx.host, tenant: ctx.guild)

    assert cancelled.status == :cancelled
    assert cancelled.sync_version > poll.sync_version

    session = reload(ctx, ctx.session)
    assert session.starts_at == ctx.session.starts_at
    refute Ash.load!(session, :day_pending?, authorize?: false).day_pending?
  end

  test "a tentative session's poll can't be cancelled", ctx do
    {:ok, session} =
      Scheduling.book_undecided(
        %{
          title: "Game night",
          venue_id: venue_fixture(ctx.guild).id,
          dates: days([5, 6]),
          start_time: ~T[18:00:00],
          end_time: ~T[23:00:00]
        },
        actor: ctx.host,
        tenant: ctx.guild
      )

    poll = Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)

    assert {:error, %Ash.Error.Invalid{} = error} =
             Scheduling.cancel_date_poll(poll, actor: ctx.host, tenant: ctx.guild)

    assert Exception.message(error) =~ ~r/Pick a day or cancel the session\.$/m
    assert reload(ctx, poll).status == :open

    # Cancelling the session itself does cancel the poll.
    assert {:ok, _} = Scheduling.cancel_session(session, actor: ctx.host, tenant: ctx.guild)
    assert reload(ctx, poll).status == :cancelled
  end

  test "a member who isn't the organiser can't decide", ctx do
    poll = date_poll_fixture(ctx.guild, ctx.host, ctx.session, days([5, 6]))
    [first, _] = options(ctx, poll)
    member = member_fixture(ctx.guild)

    assert {:error, %Ash.Error.Forbidden{}} = decide(ctx, poll, first, member)

    assert {:error, %Ash.Error.Forbidden{}} =
             Scheduling.cancel_date_poll(poll, actor: member, tenant: ctx.guild)

    assert reload(ctx, poll).status == :open
  end
end
