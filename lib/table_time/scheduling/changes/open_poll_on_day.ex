defmodule TableTime.Scheduling.Changes.OpenPollOnDay do
  @moduledoc """
  Once the session has been inserted, opens its poll on the `dates` and
  `closes_at` arguments (`DatePoll :open`, so the same defaults and checks
  apply). It runs inside the session's transaction: if the poll is refused,
  the session isn't booked either.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, session ->
      # The poll's action is authorised by the session's host, who is the
      # actor here, but the session was only just created: skip the check.
      TableTime.Scheduling.DatePoll
      |> Ash.Changeset.for_create(
        :open,
        %{
          session_id: session.id,
          dates: Ash.Changeset.get_argument(changeset, :dates),
          closes_at: Ash.Changeset.get_argument(changeset, :closes_at)
        },
        tenant: changeset.tenant,
        authorize?: false
      )
      |> Ash.create()
      |> case do
        # Opening the poll updated the session, so read it again.
        {:ok, _poll} ->
          Ash.get(session.__struct__, session.id, tenant: changeset.tenant, authorize?: false)

        {:error, error} ->
          {:error, error}
      end
    end)
  end
end
