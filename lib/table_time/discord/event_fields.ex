defmodule TableTime.Discord.EventFields do
  @moduledoc """
  A Discord scheduled event as plain fields, from the REST API or from the
  gateway (which `TableTime.Discord.Consumer` hands on with the same keys).

  Times are cut to the minute, as sessions store them. The gateway doesn't
  say who created an event or whether it recurs, so those are only known
  from REST.
  """

  @type t :: %{
          id: integer(),
          name: String.t(),
          description: String.t(),
          location: String.t() | nil,
          starts_at: DateTime.t() | nil,
          ends_at: DateTime.t() | nil,
          entity_type: integer(),
          status: integer(),
          creator_id: integer() | nil,
          creator_bot?: boolean() | nil,
          recurring?: boolean()
        }

  @spec from_rest(map()) :: t()
  def from_rest(event) do
    creator = event["creator"]

    event
    |> from_gateway()
    |> Map.merge(%{
      creator_id: creator && to_integer(creator["id"]),
      creator_bot?: creator && creator["bot"] == true,
      recurring?: event["recurrence_rule"] != nil
    })
  end

  @spec from_gateway(map()) :: t()
  def from_gateway(event) do
    %{
      id: to_integer(event["id"]),
      name: event["name"],
      description: event["description"] || "",
      location: (event["entity_metadata"] || %{})["location"],
      starts_at: time(event["scheduled_start_time"]),
      ends_at: time(event["scheduled_end_time"]),
      entity_type: event["entity_type"],
      status: event["status"],
      creator_id: nil,
      creator_bot?: nil,
      recurring?: false
    }
  end

  @doc "What a session's baseline keeps: the fields both sides can edit."
  @spec baseline(t()) :: map()
  def baseline(fields),
    do: Map.take(fields, [:name, :description, :location, :starts_at, :ends_at])

  @doc "A session's baseline, in the same shape; `nil` if it has none."
  @spec session_baseline(map()) :: map() | nil
  def session_baseline(%{discord_event_name: nil}), do: nil

  def session_baseline(session) do
    %{
      name: session.discord_event_name,
      description: session.discord_event_description,
      location: session.discord_event_location,
      starts_at: session.discord_event_starts_at,
      ends_at: session.discord_event_ends_at
    }
  end

  defp time(nil), do: nil

  defp time(iso) do
    {:ok, time, _offset} = DateTime.from_iso8601(iso)
    %{DateTime.truncate(time, :second) | second: 0}
  end

  defp to_integer(nil), do: nil
  defp to_integer(id) when is_integer(id), do: id
  defp to_integer(id), do: String.to_integer(id)
end
