defmodule TableTime.Scheduling.Calculations.OptionTimes do
  @moduledoc """
  When a poll's candidate day would start or end: the session's wall-clock
  start time on that date, in the session's time zone, and the session's
  length after it. A day across a DST change keeps its wall-clock start.

      calculate :starts_at, :utc_datetime, {OptionTimes, field: :starts_at}

  `field: :started?` is whether that start has come, as of the load.

  A module calculation, rather than an `expr`, because the time zone
  arithmetic is done in Elixir (`Changes.SetTimesFromLocal.to_utc/2`). Its
  `load/3` names what it needs, and Ash loads that before `calculate/3` runs.
  """

  use Ash.Resource.Calculation

  alias TableTime.Scheduling.Changes.SetTimesFromLocal

  @impl true
  def load(_query, _opts, _context), do: [poll: [session: [:starts_at, :ends_at, :timezone]]]

  @impl true
  def calculate(options, opts, _context) do
    now = DateTime.utc_now()

    Enum.map(options, fn option ->
      {starts_at, ends_at} = for_date(option.poll.session, option.date)

      case opts[:field] do
        :ends_at -> ends_at
        :started? -> not DateTime.after?(starts_at, now)
        _starts_at -> starts_at
      end
    end)
  end

  @doc "The start and end `session` would have on `date`, in UTC."
  @spec for_date(map(), Date.t()) :: {DateTime.t(), DateTime.t()}
  def for_date(session, date) do
    local_start =
      session.starts_at |> DateTime.shift_zone!(session.timezone) |> DateTime.to_time()

    duration = DateTime.diff(session.ends_at, session.starts_at)

    {:ok, starts_at} =
      SetTimesFromLocal.to_utc(NaiveDateTime.new!(date, local_start), session.timezone)

    {starts_at, DateTime.add(starts_at, duration)}
  end
end
