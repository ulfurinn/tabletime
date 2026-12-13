defmodule TableTime.Discord.PollInputTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.PollInput

  # A Monday.
  @now ~U[2026-12-14 09:00:00Z]

  test "parse_days reads comma-separated days" do
    assert {:ok, [~D[2026-12-15], ~D[2026-12-17]]} =
             PollInput.parse_days("tue, thu", "Etc/UTC", @now)

    assert {:ok, [~D[2026-12-15], ~D[2026-12-17]]} =
             PollInput.parse_days("15 dec, 17 dec", "Etc/UTC", @now)
  end

  test "parse_days names the date it couldn't read" do
    assert {:error, message} = PollInput.parse_days("tue, nonsense", "Etc/UTC", @now)
    assert message =~ "I couldn't read that date"
  end
end
