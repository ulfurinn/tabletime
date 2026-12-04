defmodule TableTime.Scheduling.RecurrenceTest do
  use ExUnit.Case, async: true

  alias TableTime.Scheduling.Recurrence

  describe "dates/4" do
    test "weekly on Tuesdays" do
      rule = %Recurrence{frequency: :weekly, interval: 1, weekday: 2}

      assert Recurrence.dates(rule, ~D[2026-12-01], ~D[2026-12-01], ~D[2026-12-22]) ==
               [~D[2026-12-01], ~D[2026-12-08], ~D[2026-12-15], ~D[2026-12-22]]
    end

    test "every 2 weeks keeps its phase from starts_on" do
      rule = %Recurrence{frequency: :weekly, interval: 2, weekday: 2}

      assert Recurrence.dates(rule, ~D[2026-12-01], ~D[2026-12-09], ~D[2027-01-05]) ==
               [~D[2026-12-15], ~D[2026-12-29]]
    end

    test "weekly starts on the first matching weekday after starts_on" do
      rule = %Recurrence{frequency: :weekly, interval: 1, weekday: 5}

      assert hd(Recurrence.dates(rule, ~D[2026-12-01], ~D[2026-12-01], ~D[2026-12-31])) ==
               ~D[2026-12-04]
    end

    test "monthly on the 2nd Wednesday" do
      rule = %Recurrence{frequency: :monthly_nth_weekday, weekday: 3, nth: 2}

      assert Recurrence.dates(rule, ~D[2026-12-01], ~D[2026-12-01], ~D[2027-02-28]) ==
               [~D[2026-12-09], ~D[2027-01-13], ~D[2027-02-10]]
    end

    test "monthly on the last Friday, February included" do
      rule = %Recurrence{frequency: :monthly_nth_weekday, weekday: 5, nth: -1}

      assert Recurrence.dates(rule, ~D[2027-01-01], ~D[2027-01-01], ~D[2027-03-31]) ==
               [~D[2027-01-29], ~D[2027-02-26], ~D[2027-03-26]]
    end

    test "monthly skips a month whose date is before starts_on" do
      rule = %Recurrence{frequency: :monthly_nth_weekday, weekday: 3, nth: 2}

      assert Recurrence.dates(rule, ~D[2026-12-10], ~D[2026-12-01], ~D[2027-01-31]) ==
               [~D[2027-01-13]]
    end

    test "nothing before starts_on" do
      rule = %Recurrence{frequency: :weekly, interval: 1, weekday: 2}

      assert Recurrence.dates(rule, ~D[2026-12-15], ~D[2026-12-01], ~D[2026-12-15]) ==
               [~D[2026-12-15]]
    end

    test "nothing when the range is empty" do
      rule = %Recurrence{frequency: :weekly, interval: 1, weekday: 2}
      assert Recurrence.dates(rule, ~D[2026-12-01], ~D[2026-12-10], ~D[2026-12-09]) == []
    end
  end

  describe "describe/1" do
    test "weekly" do
      assert Recurrence.describe(%Recurrence{frequency: :weekly, interval: 1, weekday: 2}) ==
               "Every Tuesday"
    end

    test "every few weeks" do
      assert Recurrence.describe(%Recurrence{frequency: :weekly, interval: 2, weekday: 7}) ==
               "Every 2 weeks on Sunday"
    end

    test "monthly" do
      rule = %Recurrence{frequency: :monthly_nth_weekday, interval: 1, weekday: 3, nth: 2}
      assert Recurrence.describe(rule) == "2nd Wednesday of the month"
    end

    test "monthly on the last one" do
      rule = %Recurrence{frequency: :monthly_nth_weekday, interval: 1, weekday: 5, nth: -1}
      assert Recurrence.describe(rule) == "Last Friday of the month"
    end
  end

  describe "validation" do
    test "a monthly rule needs nth" do
      changeset =
        Ash.Changeset.for_create(Recurrence, :create, %{
          frequency: :monthly_nth_weekday,
          weekday: 3
        })

      refute changeset.valid?
    end

    test "a weekly rule has no nth" do
      changeset =
        Ash.Changeset.for_create(Recurrence, :create, %{frequency: :weekly, weekday: 3, nth: 2})

      refute changeset.valid?
    end

    test "a weekly rule is valid" do
      changeset =
        Ash.Changeset.for_create(Recurrence, :create, %{frequency: :weekly, weekday: 3})

      assert changeset.valid?
    end
  end
end
