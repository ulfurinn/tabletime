defmodule TableTime.Scheduling.Changes.MarkDayPending do
  @moduledoc """
  Once a poll has opened, updates its session (`Session :poll_opened`): a
  series' night is detached, as by any edit of the one night, and its
  calendar entry and Discord copies are marked to show the pending day.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, poll ->
      TableTime.Scheduling.Session
      |> Ash.get!(poll.session_id, tenant: changeset.tenant, authorize?: false)
      |> Ash.Changeset.for_update(:poll_opened, %{}, tenant: changeset.tenant, authorize?: false)
      |> Ash.update!()

      {:ok, poll}
    end)
  end
end
