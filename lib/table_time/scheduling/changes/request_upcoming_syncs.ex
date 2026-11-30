defmodule TableTime.Scheduling.Changes.RequestUpcomingSyncs do
  @moduledoc """
  After a guild is set up, marks its upcoming sessions for a Discord sync:
  until then they had nowhere to be posted.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, guild ->
      TableTime.Scheduling.Session
      |> Ash.Query.for_read(:upcoming, %{}, tenant: guild, authorize?: false)
      |> Ash.bulk_update!(:request_sync, %{},
        tenant: guild,
        authorize?: false,
        strategy: [:atomic, :stream]
      )

      {:ok, guild}
    end)
  end
end
