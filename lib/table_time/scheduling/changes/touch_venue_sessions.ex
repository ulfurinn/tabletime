defmodule TableTime.Scheduling.Changes.TouchVenueSessions do
  @moduledoc """
  After a venue's name or address changes, counts it as a change of its
  sessions, which calendars show them on. Sessions that have left the feeds
  don't matter any more.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.Session

  @impl true
  def change(changeset, _opts, _context) do
    if Enum.any?([:name, :address], &Ash.Changeset.changing_attribute?(changeset, &1)),
      do: Ash.Changeset.after_action(changeset, &touch_sessions/2),
      else: changeset
  end

  defp touch_sessions(changeset, venue) do
    venue_id = venue.id

    Session
    |> Ash.Query.filter(venue_id == ^venue_id and in_feeds?)
    |> Ash.bulk_update!(:touch_calendar, %{},
      tenant: changeset.tenant,
      authorize?: false,
      strategy: [:atomic, :stream]
    )

    {:ok, venue}
  end
end
