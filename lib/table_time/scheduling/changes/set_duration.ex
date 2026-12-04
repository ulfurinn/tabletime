defmodule TableTime.Scheduling.Changes.SetDuration do
  @moduledoc """
  Turns the `end_time` argument into `duration_minutes`, from `start_time`.
  An end at or before the start is after midnight. Without `end_time` the
  duration stays as it is.
  """

  use Ash.Resource.Change

  @day 24 * 60

  @impl true
  def change(changeset, _opts, _context) do
    starts = Ash.Changeset.get_attribute(changeset, :start_time)

    case Ash.Changeset.get_argument(changeset, :end_time) do
      %Time{} = ends when is_struct(starts, Time) ->
        minutes = Integer.mod(div(Time.diff(ends, starts), 60) - 1, @day) + 1
        Ash.Changeset.force_change_attribute(changeset, :duration_minutes, minutes)

      _ ->
        changeset
    end
  end
end
