defmodule TableTime.Scheduling.Changes.MarkDaySettled do
  @moduledoc """
  Once a poll has been cancelled, updates its scheduled session (`Session
  :poll_closed`), whose calendar entry and Discord copies stop showing the
  pending day. A decided poll's session was already updated by being moved
  (`Changes.DecidePoll`), and a cancelled session by its cancellation.
  """

  use Ash.Resource.Change

  alias TableTime.Scheduling.Session

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, poll ->
      opts = [tenant: changeset.tenant, authorize?: false]

      with :cancelled <- poll.status,
           {:ok, %{status: :scheduled} = session} <- Ash.get(Session, poll.session_id, opts),
           {:ok, _} <- Ash.update(session, %{}, [action: :poll_closed] ++ opts) do
        {:ok, poll}
      else
        {:error, error} -> {:error, error}
        _ -> {:ok, poll}
      end
    end)
  end
end
