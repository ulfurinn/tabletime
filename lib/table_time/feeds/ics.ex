defmodule TableTime.Feeds.ICS do
  @moduledoc """
  Writes calendars as iCalendar text (RFC 5545), strictly enough for Proton:
  CRLF line ends, lines of at most 75 octets, and every time in UTC.
  """

  @type event :: %{
          uid: String.t(),
          stamp: DateTime.t(),
          starts_at: DateTime.t(),
          ends_at: DateTime.t(),
          created_at: DateTime.t(),
          changed_at: DateTime.t(),
          sequence: non_neg_integer(),
          status: :confirmed | :cancelled,
          summary: String.t(),
          location: String.t(),
          description: String.t(),
          url: String.t()
        }

  @line_octets 75

  @doc "The calendar as text."
  @spec encode(%{name: String.t(), events: [event()]}) :: String.t()
  def encode(%{name: name, events: events}) do
    [
      "BEGIN:VCALENDAR",
      "VERSION:2.0",
      "PRODID:-//Table Time//Table Time//EN",
      "CALSCALE:GREGORIAN",
      "METHOD:PUBLISH",
      # Not a standard property, but without it Google shows the feed's
      # secret URL as the calendar's name.
      "X-WR-CALNAME:#{text(name)}",
      components(events),
      "END:VCALENDAR"
    ]
    |> List.flatten()
    |> Enum.map_join(&fold/1)
  end

  # A calendar must have a component, so an empty one gets a time zone.
  defp components([]) do
    [
      "BEGIN:VTIMEZONE",
      "TZID:UTC",
      "BEGIN:STANDARD",
      "DTSTART:19700101T000000",
      "TZOFFSETFROM:+0000",
      "TZOFFSETTO:+0000",
      "END:STANDARD",
      "END:VTIMEZONE"
    ]
  end

  defp components(events), do: Enum.map(events, &event/1)

  defp event(event) do
    [
      "BEGIN:VEVENT",
      "UID:#{event.uid}",
      "DTSTAMP:#{utc(event.stamp)}",
      "DTSTART:#{utc(event.starts_at)}",
      "DTEND:#{utc(event.ends_at)}",
      "CREATED:#{utc(event.created_at)}",
      "LAST-MODIFIED:#{utc(event.changed_at)}",
      "SEQUENCE:#{event.sequence}",
      "STATUS:#{status(event.status)}",
      "SUMMARY:#{text(event.summary)}",
      "LOCATION:#{text(event.location)}",
      "DESCRIPTION:#{text(event.description)}",
      "URL:#{event.url}",
      "END:VEVENT"
    ]
  end

  defp status(:confirmed), do: "CONFIRMED"
  defp status(:cancelled), do: "CANCELLED"

  defp utc(%DateTime{time_zone: "Etc/UTC"} = time), do: Calendar.strftime(time, "%Y%m%dT%H%M%SZ")

  defp text(text) do
    text
    |> String.replace(["\r\n", "\r"], "\n")
    |> String.replace(~r/[\x00-\x08\x0B-\x1F\x7F]/, "")
    |> String.replace(["\\", ";", ","], &("\\" <> &1))
    |> String.replace("\n", "\\n")
  end

  # Long lines continue on the next one after a space. A character isn't cut
  # in half, which not every client would put back together.
  defp fold(line), do: fold(line, @line_octets, [])

  defp fold(line, room, folded) when byte_size(line) <= room,
    do: IO.iodata_to_binary([folded, line, "\r\n"])

  defp fold(line, room, folded) do
    {head, rest} = split(line, room)
    fold(rest, @line_octets - 1, [folded, head, "\r\n "])
  end

  defp split(line, size) do
    <<head::binary-size(^size), rest::binary>> = line
    if String.valid?(head), do: {head, rest}, else: split(line, size - 1)
  end
end
