defmodule TableTime.Scheduling.Changes.RequestSessionSync do
  @moduledoc """
  After a participant or interest changes, marks its session for a Discord
  sync (the session message shows the counts) and lets the session's
  notifications go out.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      TableTime.Scheduling.Session
      |> Ash.get!(record.session_id, tenant: changeset.tenant, authorize?: false)
      |> Ash.Changeset.for_update(:request_sync, %{}, tenant: changeset.tenant, authorize?: false)
      |> Ash.update!()

      {:ok, record}
    end)
  end
end
