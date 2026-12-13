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

  describe "parse_end/3" do
    @start ~N[2026-12-04 19:00:00]

    test "a time is the same evening, or past midnight" do
      assert TimeInput.parse_end("23:00", @start, @tz) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("11pm", @start, @tz) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("01:00", @start, @tz) == {:ok, ~N[2026-12-05 01:00:00]}
    end

    test "a duration" do
      assert TimeInput.parse_end("+4h", @start, @tz) == {:ok, ~N[2026-12-04 23:00:00]}
      assert TimeInput.parse_end("+ 4h 30m", @start, @tz) == {:ok, ~N[2026-12-04 23:30:00]}
      assert TimeInput.parse_end("+90m", @start, @tz) == {:ok, ~N[2026-12-04 20:30:00]}
    end

    test "a full date" do
      assert TimeInput.parse_end("2026-12-05 12:00", @start, @tz) ==
               {:ok, ~N[2026-12-05 12:00:00]}
    end

    test "anything else is refused, with an example" do
      for text <- ["late", "", "+", "+0h", "25:00", "4h"] do
        assert {:error, message} = TimeInput.parse_end(text, @start, @tz), text
        assert message =~ "23:00"
      end
    end
  end

  describe "parse_end/3, when clocks change" do
    # Forward on 28 March 2027 (02:00 is 03:00), back on 31 October 2027.
    @spring ~N[2027-03-27 23:00:00]
    @autumn ~N[2027-10-30 23:00:00]

    test "a duration is as long as it says" do
      assert TimeInput.parse_end("+4h", @spring, @tz) == {:ok, ~N[2027-03-28 04:00:00]}
      assert TimeInput.parse_end("+5h", @autumn, @tz) == {:ok, ~N[2027-10-31 03:00:00]}
    end

    test "a duration never lands in the skipped hour" do
      assert TimeInput.parse_end("+3h30m", @spring, @tz) == {:ok, ~N[2027-03-28 03:30:00]}
    end

    test "a duration may land in the repeated hour the first time, not the second" do
      assert TimeInput.parse_end("+3h", @autumn, @tz) == {:ok, ~N[2027-10-31 02:00:00]}
      assert {:error, message} = TimeInput.parse_end("+4h", @autumn, @tz)
      assert message =~ "02:00"
      assert message =~ "twice"
    end

    test "a time in the skipped hour is refused" do
      for text <- ["02:30", "2027-03-28 02:30"] do
        assert {:error, message} = TimeInput.parse_end(text, @spring, @tz)
        assert message =~ "clocks"
      end
    end
  end

  test "what's shown for a stored time parses back to it" do
    starts = ~N[2026-12-04 19:00:00]

    for ends <- [~N[2026-12-04 23:00:00], ~N[2026-12-05 01:00:00], ~N[2026-12-06 12:00:00]] do
      assert starts |> TimeInput.format_start() |> start() == {:ok, starts}

      assert ends |> TimeInput.format_end(starts, @tz) |> TimeInput.parse_end(starts, @tz) ==
               {:ok, ends}
    end
  end

  describe "parse_time_range/1" do
    test "a start and an end, however they're separated" do
      for text <- ["19:00–23:00", "19:00-23:00", "19:00 - 23:00", "7pm-11pm", "19 to 23"] do
        assert TimeInput.parse_time_range(text) == {:ok, ~T[19:00:00], ~T[23:00:00]}, text
      end
    end

    test "a bare hour takes the other end's am or pm, when that makes the shorter night" do
      assert TimeInput.parse_time_range("7-11pm") == {:ok, ~T[19:00:00], ~T[23:00:00]}
      assert TimeInput.parse_time_range("7pm-11") == {:ok, ~T[19:00:00], ~T[23:00:00]}
      assert TimeInput.parse_time_range("7pm-1") == {:ok, ~T[19:00:00], ~T[01:00:00]}
      assert TimeInput.parse_time_range("10-2am") == {:ok, ~T[22:00:00], ~T[02:00:00]}
      assert TimeInput.parse_time_range("9:30-11pm") == {:ok, ~T[21:30:00], ~T[23:00:00]}
      # Without am or pm, it's the 24-hour clock.
      assert TimeInput.parse_time_range("7-11") == {:ok, ~T[07:00:00], ~T[11:00:00]}
      assert TimeInput.parse_time_range("18:00-2") == {:ok, ~T[18:00:00], ~T[02:00:00]}
    end

    test "an em dash separates too" do
      assert TimeInput.parse_time_range("19:00—23:00") == {:ok, ~T[19:00:00], ~T[23:00:00]}
    end

    test "an end before the start is after midnight" do
      assert TimeInput.parse_time_range("20:00–01:00") == {:ok, ~T[20:00:00], ~T[01:00:00]}
    end

    test "anything else is refused, with an example" do
      for text <- ["19:00–19:00", "evening", "19:00", ""] do
        assert {:error, message} = TimeInput.parse_time_range(text)
        assert message =~ "19:00–23:00"
      end
    end

    test "formats back" do
      assert TimeInput.format_time_range(~T[19:00:00], ~T[23:30:00]) == "19:00–23:30"
    end
  end

  describe "parse_date/3" do
    defp date(text, now \\ @now), do: TimeInput.parse_date(text, @tz, now)

    test "a weekday is the next one, today included" do
      assert date("mon") == {:ok, ~D[2026-11-30]}
      assert date("tue") == {:ok, ~D[2026-12-01]}
    end

    test "today and tomorrow, in the guild's time zone" do
      assert date("today") == {:ok, ~D[2026-11-30]}
      assert date("tomorrow", ~U[2026-11-30 23:30:00Z]) == {:ok, ~D[2026-12-02]}
    end

    test "dates; a passed one without a year is next year's" do
      assert date("15 dec") == {:ok, ~D[2026-12-15]}
      assert date("30 nov") == {:ok, ~D[2026-11-30]}
      assert date("15 nov") == {:ok, ~D[2027-11-15]}
      assert date("2026-12-15") == {:ok, ~D[2026-12-15]}
    end

    test "anything else is refused" do
      for text <- ["soon", "", "4/12", "fri 19:00"] do
        assert {:error, _} = date(text)
      end
    end

    test "formats back" do
      assert TimeInput.format_date(~D[2026-12-15]) == "2026-12-15"
    end
  end
end
