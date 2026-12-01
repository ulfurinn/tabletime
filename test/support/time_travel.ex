defmodule TableTime.TimeTravel do
  @moduledoc "Moves records to times the actions wouldn't allow."

  import Ecto.Query

  @doc "Makes `session` have ended `days` days ago, after four hours."
  def ended(session, days) do
    ends_at = DateTime.utc_now() |> DateTime.add(-days, :day) |> DateTime.truncate(:second)
    set(session, starts_at: DateTime.add(ends_at, -4, :hour), ends_at: ends_at)
  end

  @doc "Writes columns of `session` directly."
  def set(session, columns) do
    id = Ecto.UUID.dump!(session.id)

    {1, _} =
      TableTime.Repo.update_all(from(s in "sessions", where: s.id == ^id), set: columns)

    :ok
  end
end
