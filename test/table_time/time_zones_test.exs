defmodule TableTime.TimeZonesTest do
  use ExUnit.Case, async: true

  alias TableTime.TimeZones

  test "lists canonical zones" do
    assert "Europe/Stockholm" in TimeZones.all()
    assert "Etc/UTC" in TimeZones.all()
    assert TimeZones.all() == Enum.sort(TimeZones.all())
  end

  test "validates names, including links" do
    assert TimeZones.valid?("Europe/Stockholm")
    assert TimeZones.valid?("US/Pacific")
    refute TimeZones.valid?("Mars/Olympus_Mons")
    refute TimeZones.valid?(nil)
  end
end
