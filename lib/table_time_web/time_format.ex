defmodule TableTimeWeb.TimeFormat do
  @moduledoc """
  Shows session times to a viewer: in their personal time zone if they've
  set one, otherwise in the session's own.
  """

  @doc "The time zone to show `session` in for `user`."
  @spec zone_for(map(), map() | nil) :: String.t()
  def zone_for(_session, %{timezone: tz}) when is_binary(tz), do: tz
  def zone_for(session, _user), do: session.timezone

  @doc """
  The session's start and end for the viewer, e.g. "Fri 12 Dec 2026, 18:00–23:00".
  The time zone is appended when it isn't the session's own, or when
  `zone?: true`.
  """
  @spec range(map(), map() | nil, keyword()) :: String.t()
  def range(session, user, opts \\ []) do
    tz = zone_for(session, user)
    starts = DateTime.shift_zone!(session.starts_at, tz)
    ends = DateTime.shift_zone!(session.ends_at, tz)

    ends_text =
      if DateTime.to_date(starts) == DateTime.to_date(ends),
        do: Calendar.strftime(ends, "%H:%M"),
        else: Calendar.strftime(ends, "%a %-d %b, %H:%M")

    text = Calendar.strftime(starts, "%a %-d %b %Y, %H:%M") <> "–" <> ends_text

    if opts[:zone?] || tz != session.timezone, do: "#{text} (#{tz})", else: text
  end

  @doc "A UTC datetime as wall-clock time in `tz`, for `datetime-local` inputs."
  @spec to_local(DateTime.t() | nil, String.t()) :: NaiveDateTime.t() | nil
  def to_local(nil, _tz), do: nil
  def to_local(utc, tz), do: utc |> DateTime.shift_zone!(tz) |> DateTime.to_naive()
end
