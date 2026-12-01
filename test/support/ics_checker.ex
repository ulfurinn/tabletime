defmodule TableTime.ICSChecker do
  @moduledoc """
  Checks calendars the way a strict client would (RFC 5545). The `ical`
  parser forgives too much to be the only check, so it comes last, as a
  second opinion.
  """

  import ExUnit.Assertions

  @required ~w(UID DTSTAMP DTSTART DTEND)
  @text ~w(SUMMARY LOCATION DESCRIPTION)
  @utc ~r/\A\d{8}T\d{6}Z\z/

  @doc "Asserts that `body` is a valid calendar, and returns it parsed by `ical`."
  def assert_valid_ics(body) do
    assert String.ends_with?(body, "\r\n"), "doesn't end with CRLF"
    raw = body |> String.trim_trailing("\r\n") |> String.split("\r\n")

    for line <- raw do
      refute line =~ ~r/[\x00-\x08\x0A-\x1F\x7F]/, "control character in #{inspect(line)}"
      assert byte_size(line) in 1..75, "#{byte_size(line)} octets in #{inspect(line)}"
      assert String.valid?(line), "cut within a character: #{inspect(line)}"
    end

    lines = unfold(raw)
    assert hd(lines) == {"BEGIN", "VCALENDAR"}
    assert List.last(lines) == {"END", "VCALENDAR"}
    assert_balanced(lines)

    for name <- ~w(VERSION PRODID),
        do: assert(count(lines, name) == 1, "#{name} isn't there once")

    assert count(lines, "BEGIN") > 1, "no components"

    for {name, _} <- lines,
        do: assert(name == "X-WR-CALNAME" or not String.starts_with?(name, "X-"))

    events = events(lines)
    Enum.each(events, &assert_event/1)
    uids = Enum.map(events, &value(&1, "UID"))
    assert uids == Enum.uniq(uids), "repeated UIDs"

    assert {:ok, calendar} = ICal.from_binary(body)
    assert length(calendar.events) == length(events)
    calendar
  end

  defp assert_event(event) do
    for name <- @required, do: assert(count(event, name) == 1, "#{name} isn't there once")

    for name <- ~w(DTSTAMP DTSTART DTEND CREATED LAST-MODIFIED), count(event, name) > 0 do
      assert value(event, name) =~ @utc, "#{name} isn't in UTC"
    end

    assert value(event, "DTEND") > value(event, "DTSTART"), "ends before it starts"

    for {name, value} <- event, name in @text do
      refute Regex.replace(~r/\\[\;,nN]/, value, "") =~ ~r/[\;,]/, "unescaped: #{value}"
    end
  end

  defp unfold(raw) do
    raw
    |> Enum.join("\r\n")
    |> String.replace("\r\n ", "")
    |> String.split("\r\n")
    |> Enum.map(fn line ->
      assert [name, value] = String.split(line, ":", parts: 2)
      {name, value}
    end)
  end

  defp assert_balanced(lines) do
    open =
      Enum.reduce(lines, [], fn
        {"BEGIN", name}, open ->
          [name | open]

        {"END", name}, open ->
          assert [^name | rest] = open
          rest

        _, open ->
          open
      end)

    assert open == []
  end

  defp events(lines) do
    lines
    |> Enum.chunk_while(
      nil,
      fn
        {"BEGIN", "VEVENT"}, nil -> {:cont, []}
        {"END", "VEVENT"}, event -> {:cont, Enum.reverse(event), nil}
        _line, nil -> {:cont, nil}
        line, event -> {:cont, [line | event]}
      end,
      fn nil -> {:cont, nil} end
    )
  end

  defp count(lines, name), do: Enum.count(lines, &(elem(&1, 0) == name))
  defp value(lines, name), do: Enum.find_value(lines, fn {n, v} -> n == name && v end)
end
