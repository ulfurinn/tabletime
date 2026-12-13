defmodule TableTime.Scheduling.Changes.CreatePollOptions do
  @moduledoc """
  Creates a poll's options from its `dates` argument once the poll itself
  has been inserted, in the same transaction.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, poll ->
      changeset
      |> Ash.Changeset.get_argument(:dates)
      |> Enum.map(&%{poll_id: poll.id, date: &1})
      |> Ash.bulk_create(TableTime.Scheduling.DatePollOption, :create,
        tenant: changeset.tenant,
        authorize?: false,
        return_errors?: true,
        stop_on_error?: true
      )
      |> case do
        %Ash.BulkResult{status: :success} -> {:ok, poll}
        %Ash.BulkResult{errors: errors} -> {:error, errors}
      end
    end)
  end
end
