defmodule TableTime.Scheduling.Validations.NotWhileDayPending do
  @moduledoc """
  Refuses to move a session while a poll on its day is open: the poll is
  what decides the day.
  """

  use Ash.Resource.Validation

  @impl true
  def validate(changeset, _opts, _context) do
    moved? =
      Ash.Changeset.changing_attribute?(changeset, :starts_at) or
        Ash.Changeset.changing_attribute?(changeset, :ends_at)

    if moved? and day_pending?(changeset) do
      {:error, field: field(changeset), message: "can't change while the day is being voted on"}
    else
      :ok
    end
  end

  defp day_pending?(changeset) do
    changeset.data
    |> Ash.load!(:day_pending?, tenant: changeset.tenant, authorize?: false)
    |> Map.fetch!(:day_pending?)
  end

  defp field(changeset) do
    if Ash.Changeset.get_argument(changeset, :ends_at_local) != nil and
         Ash.Changeset.get_argument(changeset, :starts_at_local) == nil,
       do: :ends_at_local,
       else: :starts_at_local
  end
end
