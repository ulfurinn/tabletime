defmodule TableTime.Scheduling.SeriesPropagationTest do
  use ExUnit.Case, async: true

  alias TableTime.Scheduling.Series.Propagation
  alias TableTime.Scheduling.Session

  @now ~U[2026-12-01 12:00:00Z]

  defp night(date, attrs \\ %{}) do
    struct(
      Session,
      Map.merge(
        %{
          id: Date.to_iso8601(date),
          occurrence_date: date,
          status: :scheduled,
          detached?: false,
          date_polls: [],
          starts_at: DateTime.new!(date, ~T[18:00:00])
        },
        Map.new(attrs)
      )
    )
  end

  defp dates(sessions), do: Enum.map(sessions, & &1.occurrence_date)

  test "a weekday change keeps nothing, drops the old nights and adds the new ones" do
    old = [night(~D[2026-12-08]), night(~D[2026-12-15])]
    new = [~D[2026-12-10], ~D[2026-12-17]]

    assert %{keep: [], drop: drop, add: ^new} = Propagation.plan(new, old, @now)
    assert dates(drop) == [~D[2026-12-08], ~D[2026-12-15]]
  end

  test "a change that keeps the dates keeps every night" do
    old = [night(~D[2026-12-08]), night(~D[2026-12-15])]

    assert %{keep: keep, drop: [], add: []} =
             Propagation.plan([~D[2026-12-08], ~D[2026-12-15]], old, @now)

    assert dates(keep) == [~D[2026-12-08], ~D[2026-12-15]]
  end

  test "detached, cancelled and started nights are neither dropped nor booked again" do
    old = [
      night(~D[2026-12-01], starts_at: ~U[2026-12-01 11:00:00Z]),
      night(~D[2026-12-08], detached?: true),
      night(~D[2026-12-15], status: :cancelled)
    ]

    assert %{keep: [], drop: [], add: [~D[2026-12-22]]} =
             Propagation.plan(
               [~D[2026-12-01], ~D[2026-12-08], ~D[2026-12-15], ~D[2026-12-22]],
               old,
               @now
             )

    assert %{drop: []} = Propagation.plan([], old, @now)
  end

  describe "empty?/1" do
    test "nobody going, nobody interested, never on Discord" do
      assert Propagation.empty?(night(~D[2026-12-08], participants: [], interests: []))

      refute Propagation.empty?(night(~D[2026-12-08], participants: [:someone], interests: []))
      refute Propagation.empty?(night(~D[2026-12-08], participants: [], interests: [:someone]))

      refute Propagation.empty?(
               night(~D[2026-12-08], participants: [], interests: [], discord_message_id: 1)
             )

      refute Propagation.empty?(
               night(~D[2026-12-08], participants: [], interests: [], discord_event_id: 1)
             )
    end

    test "a poll on its day that is open or was on Discord counts" do
      empty = [participants: [], interests: []]

      refute Propagation.empty?(night(~D[2026-12-08], empty ++ [date_polls: [%{status: :open}]]))

      refute Propagation.empty?(
               night(
                 ~D[2026-12-08],
                 empty ++ [date_polls: [%{status: :cancelled, discord_message_id: 1}]]
               )
             )

      assert Propagation.empty?(
               night(
                 ~D[2026-12-08],
                 empty ++ [date_polls: [%{status: :cancelled, discord_message_id: nil}]]
               )
             )
    end

    test "someone who took on hosting counts; the series' own host doesn't" do
      night = night(~D[2026-12-08], participants: [], interests: [], host_id: "volunteer")

      refute Propagation.empty?(night)
      refute Propagation.empty?(night, "default")
      assert Propagation.empty?(night, "volunteer")
    end
  end
end
