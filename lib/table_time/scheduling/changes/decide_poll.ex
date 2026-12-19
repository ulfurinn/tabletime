defmodule TableTime.Scheduling.Changes.DecidePoll do
  @moduledoc """
  Decides a poll (`DatePoll :decide`) on the `option_id` argument's day, or,
  without one, on the winner: the day with the most votes, a tie going to the
  earliest. A day that has started can't be picked. With none left, the poll
  is cancelled instead, and its session stays where it is.

  Otherwise its session moves to that day (`Session :move_to_day`), and
  everyone who voted for it joins, in the order they voted, until the session
  is full.

  It all runs in a `before_action` hook, so inside the action's transaction
  and after `get_and_lock_for_update/0` has read the poll again under a lock.
  A vote (`DatePollVote :toggle`) takes the same lock, so none can land while
  the poll is being decided, and a second decision waits for the first, then
  finds the poll no longer open and fails as stale.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias Ash.Error.Changes.InvalidArgument
  alias Ash.Error.Changes.StaleRecord
  alias TableTime.Scheduling.Changes.EnsureRoom
  alias TableTime.Scheduling.{DatePollVote, Participant}

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, &decide/1)
  end

  defp decide(%{data: %{status: :open}} = changeset) do
    opts = [tenant: changeset.tenant, authorize?: false]

    poll =
      Ash.load!(
        changeset.data,
        [:session, options: [:starts_at, :ends_at, :started?, :vote_count]],
        opts
      )

    with {:ok, option} when option != nil <-
           pick(poll.options, Ash.Changeset.get_argument(changeset, :option_id)),
         {:ok, session} <- move(poll.session, option, opts),
         :ok <- join_voters(session, option, opts) do
      changeset
      |> Ash.Changeset.force_change_attribute(:decided_option_id, option.id)
      |> AshStateMachine.transition_state(:decided)
    else
      {:ok, nil} -> AshStateMachine.transition_state(changeset, :cancelled)
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  # Decided or cancelled since the caller read it.
  defp decide(changeset) do
    Ash.Changeset.add_error(
      changeset,
      StaleRecord.exception(
        resource: changeset.resource,
        filter: %{status: :open}
      )
    )
  end

  # The options come sorted by date, and `max_by` keeps the first of equals.
  defp pick(options, nil) do
    {:ok, options |> Enum.reject(& &1.started?) |> Enum.max_by(& &1.vote_count, fn -> nil end)}
  end

  defp pick(options, option_id) do
    case Enum.find(options, &(&1.id == option_id)) do
      nil ->
        refuse("That day isn't in the poll")

      option ->
        if option.started?, do: refuse("That day has already started"), else: {:ok, option}
    end
  end

  # Ash ends the message with a full stop of its own.
  defp refuse(message),
    do: {:error, InvalidArgument.exception(field: :option_id, message: message)}

  defp move(session, option, opts) do
    local = &(&1 |> DateTime.shift_zone!(session.timezone) |> DateTime.to_naive())

    Ash.update(
      session,
      %{starts_at_local: local.(option.starts_at), ends_at_local: local.(option.ends_at)},
      [action: :move_to_day] ++ opts
    )
  end

  # By `join`'s own rules, as the voter. It's only called while there's room:
  # a refused `join` would roll back the whole decision. Voters who are
  # already going stay going (`join` changes nothing for them).
  defp join_voters(session, option, opts) do
    DatePollVote
    |> Ash.Query.filter(option_id == ^option.id)
    |> Ash.Query.sort(inserted_at: :asc, id: :asc)
    |> Ash.Query.load(:user)
    |> Ash.read!(opts)
    |> Enum.reduce_while(:ok, fn vote, :ok ->
      if EnsureRoom.full?(session, opts) do
        {:halt, :ok}
      else
        case Ash.create(Participant, %{session_id: session.id},
               action: :join,
               actor: vote.user,
               tenant: opts[:tenant],
               authorize?: false
             ) do
          {:ok, _} -> {:cont, :ok}
          {:error, error} -> {:halt, {:error, error}}
        end
      end
    end)
  end
end
