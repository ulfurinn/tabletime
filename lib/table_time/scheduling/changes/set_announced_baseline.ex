defmodule TableTime.Scheduling.Changes.SetAnnouncedBaseline do
  @moduledoc """
  Takes a new session's times and venue as what people on Discord know, so
  that later changes can be described against it.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    # The venue is read from the argument: the relationship is only managed
    # (and `venue_id` set) while the action runs.
    Ash.Changeset.force_change_attributes(changeset, %{
      announced_starts_at: Ash.Changeset.get_attribute(changeset, :starts_at),
      announced_ends_at: Ash.Changeset.get_attribute(changeset, :ends_at),
      announced_venue_id: Ash.Changeset.get_argument(changeset, :venue_id)
    })
  end
end
