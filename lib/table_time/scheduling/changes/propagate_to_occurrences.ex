defmodule TableTime.Scheduling.Changes.PropagateToOccurrences do
  @moduledoc """
  Carries a series edit over to its nights from the `from` argument on; see
  `TableTime.Scheduling.Series.Propagation`.

  A new rule starts counting from `from`, so "every 2 weeks" from this night
  means this night and every second week after it. A paused series has no
  upcoming nights, so only the series itself changes.
  """

  use Ash.Resource.Change

  alias TableTime.Scheduling.Series.Propagation

  @impl true
  def change(changeset, _opts, context) do
    from = Propagation.from(changeset)

    changeset
    |> restart_rule(from)
    |> Ash.Changeset.after_action(fn changeset, series ->
      if series.status == :active,
        do: Propagation.run(changeset.data, series, from, changeset.tenant, context.actor),
        else: {:ok, series}
    end)
  end

  defp restart_rule(changeset, from) do
    if changeset.valid? and Propagation.rule_changed?(changeset) do
      starts_on = Enum.max([from, changeset.data.starts_on], Date)
      Ash.Changeset.force_change_attribute(changeset, :starts_on, starts_on)
    else
      changeset
    end
  end
end
