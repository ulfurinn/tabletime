defmodule TableTime.Scheduling.Changes.MergeVenue do
  @moduledoc """
  Before a venue is destroyed by `merge`, moves all its series and sessions
  to the venue given in `into_id`, in the same guild, with bulk updates.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.{Series, Session, Venue}

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      into_id = Ash.Changeset.get_argument(changeset, :into_id)
      opts = [tenant: changeset.tenant, authorize?: false]

      cond do
        into_id == changeset.data.id ->
          Ash.Changeset.add_error(changeset,
            field: :into_id,
            message: "can't merge a venue into itself"
          )

        match?({:error, _}, Ash.get(Venue, into_id, opts)) ->
          Ash.Changeset.add_error(changeset, field: :into_id, message: "venue not found")

        true ->
          venue_id = changeset.data.id

          Series
          |> Ash.Query.filter(venue_id == ^venue_id)
          |> Ash.bulk_update!(
            :reassign_venue,
            %{venue_id: into_id},
            opts ++ [strategy: [:atomic, :stream]]
          )

          Session
          |> Ash.Query.filter(venue_id == ^venue_id)
          |> Ash.bulk_update!(
            :reassign_venue,
            %{venue_id: into_id},
            opts ++ [strategy: [:atomic, :stream]]
          )

          changeset
      end
    end)
  end
end
