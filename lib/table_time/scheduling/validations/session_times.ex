defmodule TableTime.Scheduling.Validations.SessionTimes do
  @moduledoc """
  Checks a session's times once they've been computed from the wall-clock
  arguments: the end must come after the start, and a new or moved start
  must be in the future.

  Errors are reported on `starts_at_local` / `ends_at_local` when those
  arguments were given, so forms show them next to the inputs.
  """

  use Ash.Resource.Validation

  alias Ash.Error.Changes.InvalidAttribute

  @impl true
  def validate(changeset, _opts, _context) do
    starts = Ash.Changeset.get_attribute(changeset, :starts_at)
    ends = Ash.Changeset.get_attribute(changeset, :ends_at)

    moved_into_past? =
      starts != nil and Ash.Changeset.changing_attribute?(changeset, :starts_at) and
        DateTime.compare(starts, DateTime.utc_now()) != :gt

    backwards? = starts != nil and ends != nil and DateTime.compare(ends, starts) != :gt

    []
    |> add_if(moved_into_past?, field(changeset, :starts_at), "must be in the future")
    |> add_if(backwards?, field(changeset, :ends_at), "must be after the start")
    |> case do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  defp add_if(errors, false, _field, _message), do: errors

  defp add_if(errors, true, field, message),
    do: [InvalidAttribute.exception(field: field, message: message) | errors]

  defp field(changeset, attribute) do
    argument = :"#{attribute}_local"
    if Ash.Changeset.get_argument(changeset, argument) != nil, do: argument, else: attribute
  end
end
