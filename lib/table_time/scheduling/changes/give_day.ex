defmodule TableTime.Scheduling.Changes.GiveDay do
  @moduledoc """
  Gives a tentative session its day when it's edited with times, once no
  poll is deciding it: one whose poll ended without a day. It then has
  Discord copies and a calendar entry like any session.

  Its times and venue become what people are taken to know, like a new
  session's (`Changes.SetAnnouncedBaseline`): it was never announced, so
  nothing about it has changed for anyone.

  Runs after `Changes.SetTimesFromLocal` and `Validations.NotWhileDayPending`.
  """

  use Ash.Resource.Change

  @impl true
  def change(%{data: %{tentative?: true}} = changeset, _opts, _context) do
    if times_given?(changeset) and not day_pending?(changeset) do
      venue_id = Ash.Changeset.get_argument(changeset, :venue_id) || changeset.data.venue_id

      Ash.Changeset.force_change_attributes(changeset, %{
        tentative?: false,
        announced_starts_at: Ash.Changeset.get_attribute(changeset, :starts_at),
        announced_ends_at: Ash.Changeset.get_attribute(changeset, :ends_at),
        announced_venue_id: venue_id
      })
    else
      changeset
    end
  end

  def change(changeset, _opts, _context), do: changeset

  defp times_given?(changeset) do
    Ash.Changeset.get_argument(changeset, :starts_at_local) != nil or
      Ash.Changeset.get_argument(changeset, :ends_at_local) != nil
  end

  defp day_pending?(changeset) do
    changeset.data
    |> Ash.load!(:day_pending?, tenant: changeset.tenant, authorize?: false)
    |> Map.fetch!(:day_pending?)
  end
end
