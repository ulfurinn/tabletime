defmodule TableTime.Scheduling.Changes.CancelOpenPoll do
  @moduledoc """
  Cancels the open poll on a session's day, if there is one (`DatePoll
  :cancel`), when the session is cancelled or completed, in the same
  transaction.

  The poll is locked before the session row is updated: deciding a poll
  (`Changes.DecidePoll`) takes the poll's lock and then the session's, and
  taking them in the same order here means the two can't deadlock. If a
  decision is under way, this waits for it, and then finds the poll decided.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.DatePoll

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      case lock_open_poll(changeset) do
        {:ok, poll} -> Ash.Changeset.put_context(changeset, :open_poll, poll)
        {:error, error} -> Ash.Changeset.add_error(changeset, error)
      end
    end)
    |> Ash.Changeset.after_action(fn changeset, session ->
      case changeset.context[:open_poll] do
        nil ->
          {:ok, session}

        poll ->
          opts = [action: :cancel, tenant: changeset.tenant, authorize?: false]
          with {:ok, _} <- Ash.update(poll, %{}, opts), do: {:ok, session}
      end
    end)
  end

  defp lock_open_poll(changeset) do
    session_id = changeset.data.id

    DatePoll
    |> Ash.Query.filter(session_id == ^session_id and status == :open)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one(tenant: changeset.tenant, authorize?: false)
  end
end
