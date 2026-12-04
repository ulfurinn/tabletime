defmodule TableTime.Scheduling.Changes.DetachOccurrence do
  @moduledoc """
  Marks a series' night as changed on its own ("this one"), so that later
  edits to the series leave it alone. Saving a night without changing
  anything doesn't count.
  """

  use Ash.Resource.Change

  @fields [:title, :description, :capacity, :planned_games, :timezone, :starts_at, :ends_at]

  @impl true
  def change(%{data: %{series_id: series_id}} = changeset, _opts, _context)
      when series_id != nil do
    if changes?(changeset),
      do: Ash.Changeset.force_change_attribute(changeset, :detached?, true),
      else: changeset
  end

  def change(changeset, _opts, _context), do: changeset

  # The venue's relationship is only managed while the action runs, so it's
  # read from the argument.
  defp changes?(changeset) do
    venue_id = Ash.Changeset.get_argument(changeset, :venue_id)

    Enum.any?(@fields, &Ash.Changeset.changing_attribute?(changeset, &1)) or
      (venue_id != nil and venue_id != changeset.data.venue_id)
  end
end
