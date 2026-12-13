defmodule TableTime.Scheduling.Changes.SetAnnouncedBaseline do
  @moduledoc """
  Takes a new session's times and venue as what people on Discord know, so
  that later changes can be described against it.

  With `times_only?: true`, only the times: for a session moved to the day
  its poll was decided on, which the decision announcement tells people.

      change {TableTime.Scheduling.Changes.SetAnnouncedBaseline, times_only?: true}
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, _context) do
    times = %{
      announced_starts_at: Ash.Changeset.get_attribute(changeset, :starts_at),
      announced_ends_at: Ash.Changeset.get_attribute(changeset, :ends_at)
    }

    if opts[:times_only?] do
      Ash.Changeset.force_change_attributes(changeset, times)
    else
      # The venue is read from the argument: the relationship is only managed
      # (and `venue_id` set) while the action runs.
      Ash.Changeset.force_change_attributes(
        changeset,
        Map.put(times, :announced_venue_id, Ash.Changeset.get_argument(changeset, :venue_id))
      )
    end
  end
end
