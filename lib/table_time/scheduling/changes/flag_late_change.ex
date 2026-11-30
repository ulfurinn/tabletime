defmodule TableTime.Scheduling.Changes.FlagLateChange do
  @moduledoc """
  Sets `late_change?` on a session for the change being made, and, when it is
  late, `late_announcement_pending?`, which stays set until Discord has been
  told.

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

  require Ash.Expr

  @impl true
  def change(changeset, opts, _context) do
    late? = (opts[:cancel?] || relevant_change?(changeset)) && within_window?(changeset)
    changeset = Ash.Changeset.force_change_attribute(changeset, :late_change?, late? == true)

    if late? do
      # Written whatever the record says: it may have been loaded while an
      # earlier change was pending, and Ash skips changes that change nothing.
      Ash.Changeset.atomic_update(
        changeset,
        :late_announcement_pending?,
        Ash.Expr.expr(true)
      )
    else
      changeset
    end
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

    TableTime.Scheduling.within_late_window?(earliest_start, guild)
  end
end
