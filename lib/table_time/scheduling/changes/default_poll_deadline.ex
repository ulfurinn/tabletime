defmodule TableTime.Scheduling.Changes.DefaultPollDeadline do
  @moduledoc """
  Fills in a poll's `closes_at` when none is given: the guild's late-change
  window before the latest it may close (`Validations.PollDates.latest_deadline/2`:
  the earliest day, or the session's own day if that comes first), so the
  session isn't moved at the last minute. If that has already passed, an
  hour from now; if even that is too late, `latest` itself, and the
  validation refuses the poll as too soon.

  Runs before `Validations.PollDates`, which checks the deadline either way.
  """

  use Ash.Resource.Change

  alias TableTime.Scheduling.{Guild, Session}
  alias TableTime.Scheduling.Validations.PollDates

  @impl true
  def change(changeset, _opts, _context) do
    session_id = Ash.Changeset.get_attribute(changeset, :session_id)
    dates = Ash.Changeset.get_argument(changeset, :dates)

    with nil <- Ash.Changeset.get_attribute(changeset, :closes_at),
         [_ | _] <- dates,
         {:ok, %Session{} = session} <- get_session(session_id, changeset.tenant) do
      guild = Ash.get!(Guild, changeset.tenant, authorize?: false)

      Ash.Changeset.force_change_attribute(
        changeset,
        :closes_at,
        deadline(session, dates, guild.late_change_window_hours)
      )
    else
      _ -> changeset
    end
  end

  defp get_session(nil, _tenant), do: :error
  defp get_session(id, tenant), do: Ash.get(Session, id, tenant: tenant, authorize?: false)

  defp deadline(session, dates, window_hours) do
    {latest, _} = PollDates.latest_deadline(session, dates)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    by_window = DateTime.add(latest, -window_hours, :hour)
    in_an_hour = DateTime.add(now, 1, :hour)

    cond do
      DateTime.after?(by_window, now) -> by_window
      not DateTime.after?(in_an_hour, latest) -> in_an_hour
      true -> latest
    end
  end
end
