defmodule TableTime.Discord.EventFieldsTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.EventFields

  @rest %{
    "id" => "500",
    "name" => "Friday games",
    "description" => "Bring snacks",
    "entity_type" => 3,
    "status" => 1,
    "entity_metadata" => %{"location" => "Café Meeple"},
    "scheduled_start_time" => "2026-12-20T17:00:30.123000+00:00",
    "scheduled_end_time" => "2026-12-20T22:00:00+00:00",
    "creator_id" => "5",
    "creator" => %{"id" => "5", "bot" => false}
  }

  test "a REST event, with times to the minute" do
    fields = EventFields.from_rest(@rest)

    assert fields.id == 500
    assert fields.name == "Friday games"
    assert fields.description == "Bring snacks"
    assert fields.location == "Café Meeple"
    assert fields.starts_at == ~U[2026-12-20 17:00:00Z]
    assert fields.ends_at == ~U[2026-12-20 22:00:00Z]
    assert fields.entity_type == 3
    assert fields.status == 1
    assert fields.creator_id == 5
    assert fields.creator_bot? == false
    assert fields.recurring? == false
  end

  test "a missing description is empty, and a missing location or end is nil" do
    fields =
      @rest
      |> Map.drop(["description", "scheduled_end_time"])
      |> Map.put("entity_metadata", nil)
      |> EventFields.from_rest()

    assert fields.description == ""
    assert fields.location == nil
    assert fields.ends_at == nil
  end

  test "a bot's event, and a recurring one" do
    fields =
      @rest
      |> Map.put("creator", %{"id" => "5", "bot" => true})
      |> Map.put("recurrence_rule", %{"frequency" => 2})
      |> EventFields.from_rest()

    assert fields.creator_bot? == true
    assert fields.recurring? == true
  end

  test "an event without its creator" do
    fields = @rest |> Map.drop(["creator", "creator_id"]) |> EventFields.from_rest()
    assert fields.creator_id == nil
    assert fields.creator_bot? == nil
  end

  test "a gateway event knows nothing of its creator or recurrence" do
    fields = EventFields.from_gateway(@rest)

    assert fields.name == "Friday games"
    assert fields.creator_id == nil
    assert fields.creator_bot? == nil
    assert fields.recurring? == false
  end

  test "the baseline is the five fields both sides edit" do
    assert EventFields.baseline(EventFields.from_rest(@rest)) == %{
             name: "Friday games",
             description: "Bring snacks",
             location: "Café Meeple",
             starts_at: ~U[2026-12-20 17:00:00Z],
             ends_at: ~U[2026-12-20 22:00:00Z]
           }
  end
end
