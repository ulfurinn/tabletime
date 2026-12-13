defmodule TableTime.Scheduling.Series.Materialise do
  @moduledoc """
  Books the nights of a series as sessions, up to the horizon (56 days
  ahead by default): every night of its rule that has no session yet and
  hasn't started. A date that has a session of any status is left alone, so
  a cancelled night is never booked again.

  Runs after a series is created or resumed, and daily from the
  `:materialise` trigger as the horizon moves on.
  """

  require Ash.Query

  alias TableTime.Scheduling.{Recurrence, Series, Session}

  @horizon_days Application.compile_env!(:table_time, [Series, :horizon_days])

  @doc "How many days ahead nights are booked."
  def horizon_days, do: @horizon_days

  @doc """
  Books the missing nights of an active series, from today in its time
  zone. `today:` sets the day to count from instead (for tests).
  """
  @spec run(Series.t(), Ash.ToTenant.t(), keyword()) :: {:ok, Series.t()} | {:error, term()}
  def run(series, guild, opts \\ [])

  def run(%Series{status: :active} = series, guild, opts) do
    today = Keyword.get_lazy(opts, :today, fn -> TableTime.Scheduling.today(series.timezone) end)
    through = Date.add(today, @horizon_days)
    until = if series.ends_on, do: Enum.min([series.ends_on, through], Date), else: through
    dates = Recurrence.dates(series.recurrence, series.starts_on, today, until)
    booked = booked_dates(series, dates, guild)

    with :ok <- book(series, dates -- booked, guild) do
      series
      |> Ash.Changeset.for_update(:mark_materialised, %{through: through},
        tenant: guild,
        authorize?: false
      )
      |> Ash.update()
    end
  end

  def run(series, _guild, _opts), do: {:ok, series}

  @doc """
  The wall-clock start and end of the series' night on `date`. The end is
  the start plus the duration in real elapsed time, so a night that spans a
  clock change still lasts as long as it should.
  """
  @spec occurrence_times(Series.t(), Date.t()) :: {NaiveDateTime.t(), NaiveDateTime.t()}
  def occurrence_times(series, date) do
    starts = NaiveDateTime.new!(date, series.start_time)

    {:ok, starts_utc} =
      TableTime.Scheduling.Changes.SetTimesFromLocal.to_utc(starts, series.timezone)

    ends =
      starts_utc
      |> DateTime.add(series.duration_minutes, :minute)
      |> DateTime.shift_zone!(series.timezone)
      |> DateTime.to_naive()

    {starts, ends}
  end

  defp booked_dates(series, dates, guild) do
    Session
    |> Ash.Query.filter(series_id == ^series.id and occurrence_date in ^dates)
    |> Ash.Query.select([:occurrence_date])
    |> Ash.read!(tenant: guild, authorize?: false)
    |> Enum.map(& &1.occurrence_date)
  end

  defp book(series, dates, guild) do
    now = DateTime.utc_now()

    Enum.reduce_while(dates, :ok, fn date, :ok ->
      {starts, ends} = occurrence_times(series, date)

      if started?(starts, series.timezone, now) do
        {:cont, :ok}
      else
        case create(series, date, starts, ends, guild) do
          {:ok, _} -> {:cont, :ok}
          {:error, error} -> {:halt, {:error, error}}
        end
      end
    end)
  end

  defp started?(starts, tz, now) do
    {:ok, utc} = TableTime.Scheduling.Changes.SetTimesFromLocal.to_utc(starts, tz)
    DateTime.compare(utc, now) != :gt
  end

  defp create(series, date, starts, ends, guild) do
    Session
    |> Ash.Changeset.for_create(
      :create_occurrence,
      %{
        title: series.title,
        description: series.description,
        capacity: series.capacity,
        planned_games: series.planned_games,
        timezone: series.timezone,
        host_id: series.default_host_id,
        series_id: series.id,
        occurrence_date: date,
        venue_id: series.venue_id,
        starts_at_local: starts,
        ends_at_local: ends
      },
      tenant: guild,
      authorize?: false
    )
    |> Ash.create()
  end
end
