defmodule TableTime.Scheduling.Changes.RequestUpcomingSyncs do
  @moduledoc """
  After a guild is set up, marks its sessions that aren't over for a Discord
  sync: until then they had nowhere to be posted, or Discord may have refused
  it. Cancelled ones too, which have no change of their own to come.
  """

  use Ash.Resource.Change

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, guild ->
      TableTime.Scheduling.Session
      |> Ash.Query.filter(ends_at > now())
      |> Ash.bulk_update!(:request_sync, %{},
        tenant: guild,
        authorize?: false,
        strategy: [:atomic, :stream]
      )

      {:ok, guild}
    end)
  end
end
