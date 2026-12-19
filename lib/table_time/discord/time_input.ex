defmodule TableTime.Discord.TimeInput do
  @moduledoc """
  Reads the times people type in Discord, which has no date picker, as
  wall-clock times: `fri 19:00`, `tomorrow 7pm`, `4 dec 19:00`,
  `2026-12-04 19:00`; and for the end `23:00`, `+4h` or a full date.

  Forms that mean different days to different people, such as `4/12`, aren't
  guessed at.
  """

  @weekdays ~w(monday tuesday wednesday thursday friday saturday sunday)
  @months ~w(january february march april may june july august september october november december)

  @start_error "I couldn't read that start. Try something like fri 19:00, tomorrow 7pm, " <>
                 "4 dec 19:00 or 2026-12-04 19:00."
  @end_error "I couldn't read that end. Try something like 23:00 or +4h."
  @range_error "I couldn't read that time. Try something like 19:00–23:00 or 7pm-11pm."
  @date_error "I couldn't read that date. Try something like tue, 15 dec or 2026-12-15."

  @doc "Reads a start, in the time zone `tz`, as of `now`."
  @spec parse_start(String.t(), String.t(), DateTime.t()) ::
          {:ok, NaiveDateTime.t()} | {:error, String.t()}
  def parse_start(text, tz, now \\ DateTime.utc_now()) do
    local_now = now |> DateTime.shift_zone!(tz) |> DateTime.to_naive()

    with {:ok, date, time} <- split(normalize(text)),
         {:ok, time} <- time(time),
         {:ok, date} <- date(date, time, local_now) do
      check_gap(NaiveDateTime.new!(date, time), tz)
    else
      _ -> {:error, @start_error}
    end
  end

  @doc "Reads an end, relative to the start, in the time zone `tz`."
  @spec parse_end(String.t(), NaiveDateTime.t(), String.t()) ::
          {:ok, NaiveDateTime.t()} | {:error, String.t()}
  def parse_end(text, start, tz) do
    text = normalize(text)

    with :error <- duration(text, start, tz),
         :error <- end_time(text, start, tz),
         :error <- full(text, tz) do
      {:error, @end_error}
    end
  end

  @doc """
  Reads a time of day and an end, e.g. `19:00–23:00` or `7pm to 11pm`. An
  end at or before the start is after midnight, but not the same time.
  """
  @spec parse_time_range(String.t()) :: {:ok, Time.t(), Time.t()} | {:error, String.t()}
  def parse_time_range(text) do
    with [starts, ends] <- String.split(normalize(text), ~r/ ?(?:–|—|-| to ) ?/, parts: 2),
         {:ok, starts, ends} <- range_times(starts, ends),
         false <- starts == ends do
      {:ok, starts, ends}
    else
      _ -> {:error, @range_error}
    end
  end

  # `7-11pm`, `7pm-11`, `10-2am`: once one end says am or pm, a bare hour on
  # the other may be either. Of the readings, the shortest night is meant.
  defp range_times(starts, ends) do
    with {:ok, start_readings} <- readings(starts, ends),
         {:ok, end_readings} <- readings(ends, starts) do
      pairs = for s <- start_readings, e <- end_readings, s != e, do: {s, e}

      case pairs do
        [] -> :error
        pairs -> shortest(pairs)
      end
    end
  end

  defp shortest(pairs) do
    {starts, ends} = Enum.min_by(pairs, fn {s, e} -> Integer.mod(Time.diff(e, s), 86_400) end)
    {:ok, starts, ends}
  end

  defp readings(text, other) do
    with {:ok, as_typed} <- time(text) do
      if Regex.match?(~r/[ap]m$/, other) and not Regex.match?(~r/[ap]m$/, text) do
        halves = for half <- ["am", "pm"], {:ok, time} <- [time(text <> half)], do: time
        {:ok, if(halves == [], do: [as_typed], else: halves)}
      else
        {:ok, [as_typed]}
      end
    end
  end

  @doc "A time range, in a form that reads back."
  @spec format_time_range(Time.t(), Time.t()) :: String.t()
  def format_time_range(starts, ends),
    do: Calendar.strftime(starts, "%H:%M") <> "–" <> Calendar.strftime(ends, "%H:%M")

  @doc """
  Reads a date without a time, in the time zone `tz`, as of `now`: the next
  such date, today included.
  """
  @spec parse_date(String.t(), String.t(), DateTime.t()) :: {:ok, Date.t()} | {:error, String.t()}
  def parse_date(text, tz, now \\ DateTime.utc_now()) do
    local_now = now |> DateTime.shift_zone!(tz) |> DateTime.to_naive()

    # The day's last second is still ahead of any time today, so today counts.
    case date(normalize(text), ~T[23:59:59], local_now) do
      {:ok, date} -> {:ok, date}
      :error -> {:error, @date_error}
    end
  end

  @doc "A date, in a form that reads back."
  @spec format_date(Date.t()) :: String.t()
  # `parse_date/3`'s counterpart, so it belongs here however short it is.
  # credo:disable-for-next-line Llamex.Check.NoOneLiners
  def format_date(date), do: Date.to_iso8601(date)

  @doc "A start, in a form that reads back."
  @spec format_start(NaiveDateTime.t()) :: String.t()
  def format_start(start), do: Calendar.strftime(start, "%Y-%m-%d %H:%M")

  @doc "An end, in a form that reads back with the same start."
  @spec format_end(NaiveDateTime.t(), NaiveDateTime.t(), String.t()) :: String.t()
  def format_end(ends, start, tz) do
    short = Calendar.strftime(ends, "%H:%M")
    if parse_end(short, start, tz) == {:ok, ends}, do: short, else: format_start(ends)
  end

  defp normalize(text),
    do: text |> String.downcase() |> String.trim() |> String.replace(~r/\s+/, " ")

  defp split(text) do
    case Regex.run(~r/^(.+?),? (?:at )?(\d{1,2}(?:[:.]\d{2})?(?: ?[ap]m)?)$/, text) do
      [_, date, time] -> {:ok, date, time}
      nil -> :error
    end
  end

  ## Times of day

  defp time(text) do
    case Regex.run(~r/^(\d{1,2})(?:[:.](\d{2}))?(?: ?([ap])m)?$/, text) do
      [_, hour] -> new_time(hour, "0", nil)
      [_, hour, minute] -> new_time(hour, minute, nil)
      [_, hour, "", half] -> new_time(hour, "0", half)
      [_, hour, minute, half] -> new_time(hour, minute, half)
      nil -> :error
    end
  end

  defp new_time(hour, minute, half) do
    with {:ok, hour} <- hour(String.to_integer(hour), half),
         {:ok, time} <- Time.new(hour, String.to_integer(minute), 0) do
      {:ok, time}
    else
      _ -> :error
    end
  end

  defp hour(hour, nil), do: {:ok, hour}
  defp hour(12, "a"), do: {:ok, 0}
  defp hour(12, "p"), do: {:ok, 12}
  defp hour(hour, "a") when hour in 1..11, do: {:ok, hour}
  defp hour(hour, "p") when hour in 1..11, do: {:ok, hour + 12}
  defp hour(_hour, _half), do: :error

  ## Dates

  defp date("today", _time, now), do: {:ok, NaiveDateTime.to_date(now)}
  defp date("tomorrow", _time, now), do: {:ok, now |> NaiveDateTime.to_date() |> Date.add(1)}

  defp date(text, time, now) do
    cond do
      day = position(@weekdays, text) ->
        {:ok, next_weekday(day, time, now)}

      match = Regex.run(~r/^(\d{4})-(\d{1,2})-(\d{1,2})$/, text) ->
        [_, year, month, day] = match
        new_date(String.to_integer(year), String.to_integer(month), day)

      match = Regex.run(~r/^(\d{1,2}) ([a-z]+)(?: (\d{4}))?$/, text) ->
        [_, day, month | year] = match
        month_date(day, month, year, time, now)

      match = Regex.run(~r/^([a-z]+) (\d{1,2})(?: (\d{4}))?$/, text) ->
        [_, month, day | year] = match
        month_date(day, month, year, time, now)

      true ->
        :error
    end
  end

  # 1-based, by full name or the first three letters.
  defp position(names, text) do
    case Enum.find_index(names, &(text == &1 or text == String.slice(&1, 0, 3))) do
      nil -> nil
      index -> index + 1
    end
  end

  defp next_weekday(day, time, now) do
    today = NaiveDateTime.to_date(now)
    date = Date.add(today, Integer.mod(day - Date.day_of_week(today), 7))
    if ahead?(date, time, now), do: date, else: Date.add(date, 7)
  end

  defp month_date(day, month, year, time, now) do
    case {position(@months, month), year} do
      {nil, _} -> :error
      {month, [year]} -> new_date(String.to_integer(year), month, day)
      {month, []} -> next_date(month, day, time, now)
    end
  end

  # The next such date: within eight years, for 29 February.
  defp next_date(month, day, time, now) do
    Enum.find_value(now.year..(now.year + 8), :error, fn year ->
      case new_date(year, month, day) do
        {:ok, date} -> ahead?(date, time, now) && {:ok, date}
        :error -> nil
      end
    end)
  end

  defp new_date(year, month, day) do
    case Date.new(year, month, String.to_integer(day)) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> :error
    end
  end

  defp ahead?(date, time, now),
    do: NaiveDateTime.compare(NaiveDateTime.new!(date, time), now) == :gt

  defp check_gap(naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:gap, _, _} ->
        {:error,
         "#{Calendar.strftime(naive, "%H:%M")} doesn't exist that day: clocks go forward then."}

      _ ->
        {:ok, naive}
    end
  end

  ## Ends

  defp duration(text, start, tz) do
    case Regex.run(~r/^\+ ?(?:(\d{1,2}) ?h)? ?(?:(\d{1,3}) ?m)?$/, text) do
      [_, hours] -> add(start, hours, "0", tz)
      [_, "", minutes] -> add(start, "0", minutes, tz)
      [_, hours, minutes] -> add(start, hours, minutes, tz)
      _ -> :error
    end
  end

  defp add(start, hours, minutes, tz) do
    case String.to_integer(hours) * 60 + String.to_integer(minutes) do
      0 -> :error
      minutes -> start |> first(tz) |> DateTime.add(minutes, :minute) |> to_wall_clock(tz)
    end
  end

  # As `Changes.SetTimesFromLocal` reads a wall-clock time: one that happens
  # twice is the first.
  defp first(naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, time} -> time
      {:ambiguous, first, _second} -> first
      {:gap, _before, just_after} -> just_after
    end
  end

  defp to_wall_clock(time, tz) do
    naive = DateTime.to_naive(time)

    if DateTime.compare(first(naive, tz), time) == :eq do
      {:ok, naive}
    else
      {:error,
       "#{Calendar.strftime(naive, "%H:%M")} happens twice that day: clocks go back then. " <>
         "Pick an end before or after that hour."}
    end
  end

  defp end_time(text, start, tz) do
    with {:ok, time} <- time(text) do
      ends = NaiveDateTime.new!(NaiveDateTime.to_date(start), time)

      if NaiveDateTime.compare(ends, start) == :gt,
        do: check_gap(ends, tz),
        else: ends |> NaiveDateTime.add(1, :day) |> check_gap(tz)
    end
  end

  defp full(text, tz) do
    with {:ok, date, time} <- split(text),
         [_, year, month, day] <- Regex.run(~r/^(\d{4})-(\d{1,2})-(\d{1,2})$/, date),
         {:ok, date} <- new_date(String.to_integer(year), String.to_integer(month), day),
         {:ok, time} <- time(time) do
      check_gap(NaiveDateTime.new!(date, time), tz)
    else
      _ -> :error
    end
  end
end
