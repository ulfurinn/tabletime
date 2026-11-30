defmodule TableTime.Scheduling.Changes.SetTimesFromLocal do
  @moduledoc """
  Turns the wall-clock `starts_at_local` / `ends_at_local` arguments into the
  stored UTC `starts_at` / `ends_at`, in the session's time zone.

  On update, a missing local time is taken from the stored one, so changing
  only the time zone keeps the wall-clock times and moves the instants.

  Times are kept to the minute. A wall time that falls into a DST gap is moved past the gap; an ambiguous
  one (the repeated hour) takes the earlier instant.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    tz = Ash.Changeset.get_attribute(changeset, :timezone)
    starts = Ash.Changeset.get_argument(changeset, :starts_at_local)
    ends = Ash.Changeset.get_argument(changeset, :ends_at_local)

    if tz && (starts || ends || Ash.Changeset.changing_attribute?(changeset, :timezone)) do
      changeset
      |> put_utc(:starts_at, starts || stored_local(changeset, :starts_at), tz)
      |> put_utc(:ends_at, ends || stored_local(changeset, :ends_at), tz)
    else
      changeset
    end
  end

  defp stored_local(%{action_type: :update, data: data}, field) do
    case Map.get(data, field) do
      nil -> nil
      utc -> utc |> DateTime.shift_zone!(data.timezone) |> DateTime.to_naive()
    end
  end

  defp stored_local(_changeset, _field), do: nil

  defp put_utc(changeset, _field, nil, _tz), do: changeset

  defp put_utc(changeset, field, naive, tz) do
    case to_utc(naive, tz) do
      # Unchanged (a form resubmitting the stored time) isn't a change, so it
      # doesn't count as moving the session.
      {:ok, utc} when utc == :erlang.map_get(field, changeset.data) -> changeset
      {:ok, utc} -> Ash.Changeset.force_change_attribute(changeset, field, utc)
      :error -> changeset
    end
  end

  @doc false
  def to_utc(naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, dt} -> {:ok, shift_utc(dt)}
      {:ambiguous, first, _second} -> {:ok, shift_utc(first)}
      {:gap, _before, just_after} -> {:ok, shift_utc(just_after)}
      {:error, _} -> :error
    end
  end

  # Sessions are booked to the minute, like `datetime-local` inputs.
  defp shift_utc(dt) do
    dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second) |> Map.put(:second, 0)
  end
end
