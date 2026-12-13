defmodule TableTime.Scheduling.Validations.PollDates do
  @moduledoc """
  Checks the days of a poll being opened on a session: 2 to 10 of them, all
  different, each starting in the future, and none on a day another night of
  the same series is on. Its deadline must be in the future and no later
  than `latest_deadline/2`: the earliest day's start, and the session's own
  start unless it's tentative, so the poll is over before the session is.
  That must leave an hour at least.

  The session must still be scheduled.
  """

  use Ash.Resource.Validation

  require Ash.Query

  alias TableTime.Scheduling.Calculations.OptionTimes
  alias TableTime.Scheduling.Session

  @min_days 2
  @max_days 10

  @impl true
  def validate(changeset, _opts, _context) do
    session_id = Ash.Changeset.get_attribute(changeset, :session_id)
    dates = Ash.Changeset.get_argument(changeset, :dates) || []

    case session_id && Ash.get(Session, session_id, tenant: changeset.tenant, authorize?: false) do
      {:ok, %Session{status: :scheduled} = session} ->
        check(session, dates, Ash.Changeset.get_attribute(changeset, :closes_at))

      _ ->
        {:error, field: :session_id, message: "is not a scheduled session"}
    end
  end

  @doc """
  The latest a poll on `session` with `dates` as its days may close, and
  what it is: `:first_day`, or `:session` when the session's current day
  comes first. A tentative session's day is only a placeholder.
  """
  @spec latest_deadline(Session.t(), [Date.t(), ...]) :: {DateTime.t(), :first_day | :session}
  def latest_deadline(session, dates) do
    first_day =
      dates |> Enum.map(&elem(OptionTimes.for_date(session, &1), 0)) |> Enum.min(DateTime)

    if not session.tentative? and DateTime.before?(session.starts_at, first_day),
      do: {session.starts_at, :session},
      else: {first_day, :first_day}
  end

  defp check(session, dates, closes_at) do
    now = DateTime.utc_now()
    starts = Enum.map(dates, &elem(OptionTimes.for_date(session, &1), 0))

    cond do
      length(dates) < @min_days or length(dates) > @max_days ->
        error(:dates, "must be #{@min_days} to #{@max_days} days")

      Enum.uniq(dates) != dates ->
        error(:dates, "must all be different")

      Enum.any?(starts, &(not DateTime.after?(&1, now))) ->
        error(:dates, "must be in the future")

      (clashes = series_clashes(session, dates)) != [] ->
        error(
          :dates,
          "#{Enum.map_join(clashes, ", ", &Date.to_iso8601/1)} already has a night of this series"
        )

      true ->
        check_deadline(session, dates, closes_at, now)
    end
  end

  defp check_deadline(session, dates, closes_at, now) do
    {latest, _} = bound = latest_deadline(session, dates)

    cond do
      closes_at != nil and not DateTime.after?(closes_at, now) ->
        error(:closes_at, "must be in the future")

      # Less than an hour for a vote isn't worth opening one.
      DateTime.before?(latest, DateTime.add(now, 1, :hour)) ->
        too_soon(bound)

      closes_at != nil and DateTime.after?(closes_at, latest) ->
        too_late(bound)

      true ->
        :ok
    end
  end

  defp too_soon({_, :session}),
    do: error(:session_id, "The session starts too soon for a vote on its day")

  defp too_soon({_, :first_day}), do: error(:dates, "start too soon for a vote")

  defp too_late({_, :session}), do: error(:closes_at, "must be no later than the session's start")
  defp too_late({_, :first_day}), do: error(:closes_at, "must be no later than the first day")

  # The local days of the series' other scheduled nights, which a poll can't
  # move this one onto.
  defp series_clashes(%{series_id: nil}, _dates), do: []

  defp series_clashes(session, dates) do
    taken =
      Session
      |> Ash.Query.filter(
        series_id == ^session.series_id and id != ^session.id and status == :scheduled
      )
      |> Ash.Query.select([:starts_at])
      |> Ash.read!(tenant: session.guild_id, authorize?: false)
      |> MapSet.new(
        &(&1.starts_at
          |> DateTime.shift_zone!(session.timezone)
          |> DateTime.to_date())
      )

    Enum.filter(dates, &MapSet.member?(taken, &1))
  end

  defp error(field, message), do: {:error, field: field, message: message}
end
