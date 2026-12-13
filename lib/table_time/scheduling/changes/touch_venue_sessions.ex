defmodule TableTime.Scheduling.Changes.TouchVenueSessions do
  @moduledoc """
  After a venue's name or address changes, counts it as a change of the
  sessions that show it: in calendars, all that are still in the feeds, and on
  Discord, the upcoming ones, and the messages of their open polls.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.Changes.RequestPollSync
  alias TableTime.Scheduling.{DatePoll, Session}

  @impl true
  def change(changeset, _opts, _context) do
    if Enum.any?([:name, :address], &Ash.Changeset.changing_attribute?(changeset, &1)),
      do: Ash.Changeset.after_action(changeset, &touch_sessions/2),
      else: changeset
  end

  defp touch_sessions(changeset, venue) do
    venue_id = venue.id
    sessions = Ash.Query.filter(Session, venue_id == ^venue_id)

    # Before the sessions, the order a poll's decision locks them in.
    {:ok, polls} =
      DatePoll
      |> Ash.Query.filter(status == :open and session.venue_id == ^venue_id)
      |> RequestPollSync.lock_and_read(changeset.tenant)

    RequestPollSync.request(polls, changeset.tenant)

    sessions |> Ash.Query.filter(in_feeds?) |> update(:touch_calendar, changeset)

    sessions
    |> Ash.Query.filter(status == :scheduled and ends_at > now())
    |> update(:request_sync, changeset)

    {:ok, venue}
  end

  defp update(sessions, action, changeset) do
    Ash.bulk_update!(sessions, action, %{},
      tenant: changeset.tenant,
      authorize?: false,
      strategy: [:atomic, :stream]
    )
  end
end
