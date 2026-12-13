defmodule TableTime.Scheduling.Changes.EnsureRoom do
  @moduledoc """
  Refuses to join a session that is full, cancelled, completed or already
  over, or that has no day yet (`tentative?`): its voters join once it has. There are no waitlists: groups are small.

  The session row is locked (`SELECT … FOR UPDATE`) inside the action's
  transaction, so two people can't take the last seat at the same time.
  Someone who has already joined passes while the session is on, which keeps
  `join` idempotent.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.{Participant, Session}

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &check/1)
  end

  defp check(changeset) do
    session_id = Ash.Changeset.get_attribute(changeset, :session_id)
    user_id = Ash.Changeset.get_attribute(changeset, :user_id)
    opts = [tenant: changeset.tenant, authorize?: false]

    session =
      Session
      |> Ash.Query.filter(id == ^session_id)
      |> Ash.Query.lock(:for_update)
      |> Ash.read_one!(opts)

    participants = Participant |> Ash.Query.filter(session_id == ^session_id)

    cond do
      session == nil ->
        Ash.Changeset.add_error(changeset, field: :session_id, message: "session not found")

      session.status != :scheduled ->
        Ash.Changeset.add_error(changeset,
          field: :session_id,
          message: "session is #{session.status}"
        )

      session.tentative? ->
        Ash.Changeset.add_error(changeset, field: :session_id, message: "session has no day yet")

      DateTime.compare(session.ends_at, DateTime.utc_now()) != :gt ->
        Ash.Changeset.add_error(changeset, field: :session_id, message: "session is over")

      Ash.exists?(Ash.Query.filter(participants, user_id == ^user_id), opts) ->
        changeset

      full?(session, opts) ->
        Ash.Changeset.add_error(changeset, field: :session_id, message: "session is full")

      true ->
        changeset
    end
  end

  @doc """
  Whether `session` has no seat left for someone who isn't going yet. For a
  caller in a transaction of its own (`Changes.DecidePoll`): there, a refused
  `join` would roll the whole transaction back.
  """
  @spec full?(map(), keyword()) :: boolean()
  def full?(session, opts) do
    session.capacity != nil and
      Participant
      |> Ash.Query.filter(session_id == ^session.id)
      |> Ash.count!(opts) >= session.capacity
  end
end
