defmodule TableTime.Discord.EventMergeTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.EventMerge

  @agreed %{
    name: "Night",
    description: "Games",
    location: "Café",
    starts_at: ~U[2026-12-20 17:00:00Z],
    ends_at: ~U[2026-12-20 22:00:00Z]
  }

  test "nothing changed" do
    assert EventMerge.merge(@agreed, @agreed, @agreed) == %{pull: %{}, push: %{}}
  end

  test "a change made only on Discord is pulled" do
    discord = %{@agreed | name: "Friday"}
    assert EventMerge.merge(@agreed, discord, @agreed) == %{pull: %{name: "Friday"}, push: %{}}
  end

  test "a change made only here is pushed" do
    desired = %{@agreed | location: "Home"}
    assert EventMerge.merge(@agreed, @agreed, desired) == %{pull: %{}, push: %{location: "Home"}}
  end

  test "when both changed a field, ours wins" do
    discord = %{@agreed | name: "Friday"}
    desired = %{@agreed | name: "Saturday"}
    assert EventMerge.merge(@agreed, discord, desired) == %{pull: %{}, push: %{name: "Saturday"}}
  end

  test "different fields changed on each side are each taken" do
    discord = %{@agreed | name: "Friday"}
    desired = %{@agreed | description: "More games"}

    assert EventMerge.merge(@agreed, discord, desired) ==
             %{pull: %{name: "Friday"}, push: %{description: "More games"}}
  end

  test "the start and the end are one field" do
    discord = %{@agreed | starts_at: ~U[2026-12-20 18:00:00Z]}
    desired = %{@agreed | ends_at: ~U[2026-12-20 23:00:00Z]}

    assert EventMerge.merge(@agreed, discord, desired) ==
             %{
               pull: %{},
               push: %{starts_at: @agreed.starts_at, ends_at: ~U[2026-12-20 23:00:00Z]}
             }
  end

  test "times moved only on Discord are pulled together" do
    discord = %{@agreed | starts_at: ~U[2026-12-20 18:00:00Z]}

    assert EventMerge.merge(@agreed, discord, @agreed) ==
             %{pull: %{starts_at: ~U[2026-12-20 18:00:00Z], ends_at: @agreed.ends_at}, push: %{}}
  end

  test "without a baseline nothing is pulled, and ours is pushed" do
    discord = %{@agreed | name: "Friday"}
    assert EventMerge.merge(nil, discord, @agreed) == %{pull: %{}, push: %{name: "Night"}}
  end
end
