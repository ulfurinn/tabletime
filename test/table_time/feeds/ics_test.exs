defmodule TableTime.Feeds.ICSTest do
  use ExUnit.Case, async: true

  import TableTime.ICSChecker

  alias TableTime.Feeds.ICS

  @event %{
    uid: "1@tabletime",
    stamp: ~U[2026-12-01 10:00:00Z],
    starts_at: ~U[2026-12-11 17:00:00Z],
    ends_at: ~U[2026-12-11 22:30:00Z],
    created_at: ~U[2026-11-30 09:08:07.123456Z],
    changed_at: ~U[2026-12-01 10:00:00Z],
    sequence: 3,
    status: :confirmed,
    summary: "Game night",
    location: "Café",
    description: "Notes",
    url: "https://example.com/s/1"
  }

  defp encode(events, name \\ "Table Time"), do: ICS.encode(%{name: name, events: events})

  defp parse(attrs) do
    [event] = [Map.merge(@event, attrs)] |> encode() |> assert_valid_ics() |> Map.get(:events)
    event
  end

  test "writes an event" do
    assert encode([@event]) ==
             """
             BEGIN:VCALENDAR
             VERSION:2.0
             PRODID:-//Table Time//Table Time//EN
             CALSCALE:GREGORIAN
             METHOD:PUBLISH
             X-WR-CALNAME:Table Time
             BEGIN:VEVENT
             UID:1@tabletime
             DTSTAMP:20261201T100000Z
             DTSTART:20261211T170000Z
             DTEND:20261211T223000Z
             CREATED:20261130T090807Z
             LAST-MODIFIED:20261201T100000Z
             SEQUENCE:3
             STATUS:CONFIRMED
             SUMMARY:Game night
             LOCATION:Café
             DESCRIPTION:Notes
             URL:https://example.com/s/1
             END:VEVENT
             END:VCALENDAR
             """
             |> String.replace("\n", "\r\n")

    assert_valid_ics(encode([@event]))
  end

  test "a cancelled event" do
    assert parse(%{status: :cancelled}).status == :cancelled
  end

  test "several events" do
    assert %{events: [_, _]} = assert_valid_ics(encode([@event, %{@event | uid: "2@tabletime"}]))
  end

  test "without events there's still a component" do
    body = encode([])
    assert %{events: []} = assert_valid_ics(body)
    assert body =~ "BEGIN:VTIMEZONE\r\nTZID:UTC\r\n"
  end

  describe "text" do
    test "folds long lines between characters" do
      for text <- [
            String.duplicate("é", 300),
            String.duplicate("🎲", 200),
            "a" <> String.duplicate("👩‍👩‍👧", 50),
            String.duplicate("x", 67),
            String.duplicate("x", 68)
          ] do
        assert parse(%{summary: text}).summary == text
      end
    end

    test "survives escaping" do
      text = ~S(One, two; three\four \n "five": six)
      event = parse(%{summary: text, location: text, description: text})
      assert {event.summary, event.location, event.description} == {text, text, text}
    end

    test "keeps line breaks, however they're written" do
      assert parse(%{description: "a\r\nb\nc\rd"}).description == "a\nb\nc\nd"
    end

    test "drops control characters" do
      assert parse(%{summary: "a\0b\e\vc\d"}).summary == "abc"
    end

    test "escapes the calendar's name" do
      assert encode([], "Games; and, more") =~ "X-WR-CALNAME:Games\\; and\\, more\r\n"
    end
  end

  describe "the checker" do
    test "refuses bare line feeds" do
      body = [@event] |> encode() |> String.replace("\r\n", "\n")
      assert_raise ExUnit.AssertionError, fn -> assert_valid_ics(body) end
    end

    test "refuses long lines" do
      body = String.replace(encode([@event]), "Game night", String.duplicate("x", 80))
      assert_raise ExUnit.AssertionError, ~r/octets/, fn -> assert_valid_ics(body) end
    end

    test "refuses an event without an end" do
      body = String.replace(encode([@event]), "DTEND:20261211T223000Z\r\n", "")
      assert_raise ExUnit.AssertionError, ~r/DTEND/, fn -> assert_valid_ics(body) end
    end

    test "refuses unescaped text" do
      body = String.replace(encode([@event]), "Game night", "Games, night")
      assert_raise ExUnit.AssertionError, ~r/unescaped/, fn -> assert_valid_ics(body) end
    end
  end
end
