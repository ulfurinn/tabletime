defmodule TableTime.Scheduling.Changes.BumpCalendarVersion do
  @moduledoc """
  Counts a change that calendars show, in `calendar_sequence`, and records
  when it was made. Incremented in the SQL UPDATE itself, like the sync
  version, so concurrent changes can't overwrite each other's count.

  With `when_shown?: true`, only if the change touches something the feed
  has: it's for the action that can change other things too.

      change {TableTime.Scheduling.Changes.BumpCalendarVersion, when_shown?: true}
  """

  use Ash.Resource.Change

  require Ash.Expr

  @shown [:title, :description, :planned_games, :starts_at, :ends_at]

  @impl true
  def change(changeset, opts, _context) do
    if opts[:when_shown?] && not shown?(changeset) do
      changeset
    else
      Enum.reduce(updates(), changeset, fn {attribute, expr}, changeset ->
        Ash.Changeset.atomic_update(changeset, attribute, expr)
      end)
    end
  end

  # What changes is only known from a record.
  @impl true
  def atomic(_changeset, [when_shown?: true], _context),
    do: {:not_atomic, "needs the record to see what changes"}

  def atomic(_changeset, _opts, _context), do: {:atomic, updates()}

  # The time too: Ash skips a plain change that changes nothing, which goes by
  # the record, and that may be stale.
  defp updates do
    %{
      calendar_sequence: Ash.Expr.expr(calendar_sequence + 1),
      calendar_changed_at: Ash.Expr.expr(now())
    }
  end

  # The venue's relationship is only managed while the action runs, so it's
  # read from the argument.
  defp shown?(changeset) do
    venue_id = Ash.Changeset.get_argument(changeset, :venue_id)

    Enum.any?(@shown, &Ash.Changeset.changing_attribute?(changeset, &1)) or
      (venue_id != nil and venue_id != changeset.data.venue_id)
  end
end
