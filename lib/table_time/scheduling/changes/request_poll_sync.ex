defmodule TableTime.Scheduling.Changes.RequestPollSync do
  @moduledoc """
  When a session changes what its open poll's message shows (its title,
  venue or time of day), marks the poll for a Discord sync (`DatePoll
  :request_sync`), in the same transaction.

  Like `Changes.CancelOpenPoll`, it locks the poll before the session row is
  updated, which is the order a decision takes the two locks in.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.DatePoll

  @shown [:title, :venue_id, :starts_at]

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      session_id = changeset.data.id

      case DatePoll
           |> Ash.Query.filter(session_id == ^session_id and status == :open)
           |> lock_and_read(changeset.tenant) do
        {:ok, polls} -> Ash.Changeset.put_context(changeset, :open_polls, polls)
        {:error, error} -> Ash.Changeset.add_error(changeset, error)
      end
    end)
    |> Ash.Changeset.after_action(fn changeset, session ->
      if Enum.any?(@shown, &(Map.get(changeset.data, &1) != Map.get(session, &1))),
        do: request(changeset.context[:open_polls] || [], changeset.tenant),
        else: :ok

      {:ok, session}
    end)
  end

  @doc """
  Locks the polls `query` finds, for `request/2` once their sessions are
  updated.
  """
  @spec lock_and_read(Ash.Query.t(), term()) :: {:ok, [struct()]} | {:error, term()}
  def lock_and_read(query, tenant) do
    query
    |> Ash.Query.lock(:for_update)
    |> Ash.read(tenant: tenant, authorize?: false)
  end

  @doc "Marks `polls` for a Discord sync."
  @spec request([struct()], term()) :: :ok
  def request(polls, tenant) do
    Enum.each(polls, fn poll ->
      poll
      |> Ash.Changeset.for_update(:request_sync, %{}, tenant: tenant, authorize?: false)
      |> Ash.update!()
    end)
  end
end
