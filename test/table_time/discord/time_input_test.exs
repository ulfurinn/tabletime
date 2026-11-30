defmodule TableTime.Discord.TimeInputTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.TimeInput

  @tz "Europe/Stockholm"
  # Monday 30 November 2026, 12:00 in Stockholm.
  @now ~U[2026-11-30 11:00:00Z]

  defp start(text, now \\ @now), do: TimeInput.parse_start(text, @tz, now)

  describe "parse_start/3" do
    test "weekdays mean the next one" do
      assert start("fri 19:00") == {:ok, ~N[2026-12-04 19:00:00]}
      assert start("Friday 19") == {:ok, ~N[2026-12-04 19:00:00]}
      assert start("fri at 7pm") == {:ok, ~N[2026-12-04 19:00:00]}
      assert start("FRI, 7:30 PM") == {:ok, ~N[2026-12-04 19:30:00]}
      assert start("fri 19.30") == {:ok, ~N[2026-12-04 19:30:00]}
    end

    test "today's weekday is today while the time is ahead, else next week" do
      assert start("mon 19:00") == {:ok, ~N[2026-11-30 19:00:00]}
      assert start("mon 11:00") == {:ok, ~N[2026-12-07 11:00:00]}
    end

    test "today and tomorrow, in the guild's time zone" do
      assert start("today 19:00") == {:ok, ~N[2026-11-30 19:00:00]}
      assert start("tomorrow 19") == {:ok, ~N[2026-12-01 19:00:00]}
      # 00:30 on 1 December in Stockholm, still November in UTC.
      assert start("today 19", ~U[2026-11-30 23:30:00Z]) == {:ok, ~N[2026-12-01 19:00:00]}
    end

    test "dates" do
      assert start("4 dec 19:00") == {:ok, ~N[2026-12-04 19:00:00]}
      assert start("Dec 4 19:00") == {:ok, ~N[2026-12-04 19:00:00]}
      assert start("4 December 2027 19:00") == {:ok, ~N[2027-12-04 19:00:00]}
      assert start("2026-12-04 19:00") == {:ok, ~N[2026-12-04 19:00:00]}
    end

    test "a date without a year that has passed is next year's" do
      assert start("4 nov 19:00") == {:ok, ~N[2027-11-04 19:00:00]}
      assert start("30 nov 11:00") == {:ok, ~N[2027-11-30 11:00:00]}
      assert start("30 nov 19:00") == {:ok, ~N[2026-11-30 19:00:00]}
    end

    test "29 February without a year is the next one" do
      assert start("29 feb 19:00") == {:ok, ~N[2028-02-29 19:00:00]}
    end

    test "anything else is refused, with an example" do
      for text <- [
            "4/12 19:00",
            "19:00",
            "fri",
            "soon",
            "",
            "fri 25:00",
            "fri 19:75",
            "fri 13pm",
            "fri 0pm",
            "31 feb 19:00",
            "2026-13-01 19:00",
            "4 dec 2026"
          ] do
        assert {:error, message} = start(text), text
        assert message =~ "fri 19:00"
      end
    end

    test "a time skipped when clocks go forward is refused" do
      assert {:error, message} = start("2027-03-28 02:30")
      assert message =~ "clocks"
    end

    test "a time that happens twice is fine" do
      assert start("2027-10-31 02:30") == {:ok, ~N[2027-10-31 02:30:00]}
    end
  end

  describe "parse_end/2" do
    @start ~N[2026-12-04 19:00:00]

    test "a time is the same evening, or past midnight" do
      assert TimeInput.parse_end("23:00", @start) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("11pm", @start) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("01:00", @start) == {:ok, ~N[2026-12-05 01:00:00]}
    end

    test "a duration" do
      assert TimeInput.parse_end("+4h", @start) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("+ 4h 30m", @start) == {:ok, ~N[2026-12-04 23:30:00]}
      assert TimeInput.parse_end("+90m", @start) == {:ok, ~N[2026-12-04 20:30:00]}
    end

    test "a full date" do
      assert TimeInput.parse_end("2026-12-05 12:00", @start) == {:ok, ~N[2026-12-05 12:00:00]}
    end

    test "anything else is refused, with an example" do
      for text <- ["late", "", "+", "+0h", "25:00", "4h"] do
        assert {:error, message} = TimeInput.parse_end(text, @start), text
        assert message =~ "23:00"
      end
    end
  end

  test "what's shown for a stored time parses back to it" do
    starts = ~N[2026-12-04 19:00:00]

    for ends <- [~N[2026-12-04 23:00:00], ~N[2026-12-05 01:00:00], ~N[2026-12-06 12:00:00]] do
      assert starts |> TimeInput.format_start() |> start() == {:ok, starts}
      assert ends |> TimeInput.format_end(starts) |> TimeInput.parse_end(starts) == {:ok, ends}
    end
  end
end
