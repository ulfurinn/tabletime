defmodule TableTime.Scheduling.Changes.MaterialiseOccurrences do
  @moduledoc """
  Books a series' missing nights once the series is saved, so people see
  them straight away; see `TableTime.Scheduling.Series.Materialise`.

  `after_action` runs inside the action's transaction, after the row is
  written: if booking fails, the series change is rolled back with it.
  """

  use Ash.Resource.Change

  alias TableTime.Scheduling.Series.Materialise

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, series ->
      Materialise.run(series, changeset.tenant)
    end)
  end
end
