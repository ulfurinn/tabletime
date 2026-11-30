defmodule TableTime.Scheduling.Changes.FlagLateChange do
  @moduledoc """
  Sets `late_change?` on a session for the change being made.

  A change is late when it moves the time or the venue, or cancels the
  session, within the guild's late-change window before the start. Calendar
  subscribers may not see such a change in time (Google refreshes feeds
  every 12–24 hours), so the notification carries the flag and Discord warns
  people directly.

  The window is measured against the earlier of the old and the new start,
  so moving next week's session to tomorrow is late too.

      change {TableTime.Scheduling.Changes.FlagLateChange, cancel?: true}
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, _context) do
    late? = (opts[:cancel?] || relevant_change?(changeset)) && within_window?(changeset)
    Ash.Changeset.force_change_attribute(changeset, :late_change?, late? == true)
  end

  defp relevant_change?(changeset) do
    venue_id = Ash.Changeset.get_argument(changeset, :venue_id)

    Ash.Changeset.changing_attribute?(changeset, :starts_at) or
      Ash.Changeset.changing_attribute?(changeset, :ends_at) or
      (venue_id != nil and venue_id != changeset.data.venue_id)
  end

  defp within_window?(changeset) do
    guild = Ash.get!(TableTime.Scheduling.Guild, changeset.tenant, authorize?: false)

    earliest_start =
      Enum.min(
        [changeset.data.starts_at, Ash.Changeset.get_attribute(changeset, :starts_at)],
        DateTime
      )

    DateTime.diff(earliest_start, DateTime.utc_now(), :hour) < guild.late_change_window_hours
  end
end
