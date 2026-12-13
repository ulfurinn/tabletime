defmodule TableTime.Scheduling.Changes.SetTimesFromDates do
  @moduledoc """
  For a session booked without a day: gives it the times of the earliest of
  its candidate `dates`, from the wall-clock `start_time` and `end_time`. An
  end at or before the start is after midnight.

  It fills in the `*_local` arguments and leaves the rest to
  `Changes.SetTimesFromLocal`, so it must run before it.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    dates = Ash.Changeset.get_argument(changeset, :dates)
    start_time = Ash.Changeset.get_argument(changeset, :start_time)
    end_time = Ash.Changeset.get_argument(changeset, :end_time)

    if is_list(dates) and dates != [] do
      date = Enum.min(dates, Date)
      starts = NaiveDateTime.new!(date, start_time)
      end_date = if Time.compare(end_time, start_time) == :gt, do: date, else: Date.add(date, 1)

      changeset
      |> Ash.Changeset.set_argument(:starts_at_local, starts)
      |> Ash.Changeset.set_argument(:ends_at_local, NaiveDateTime.new!(end_date, end_time))
    else
      changeset
    end
  end
end
