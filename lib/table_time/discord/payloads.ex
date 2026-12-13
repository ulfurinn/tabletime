defmodule TableTime.Discord.Payloads do
  @moduledoc """
  What a session looks like on Discord: its scheduled event and its message.

  Everything people typed goes into the message's embed, where mentions don't
  ping, and is cut to Discord's limits.
  """

  @external 3
  @guild_only 2

  # Discord's limits for an event, in UTF-16 units.
  @name_max 100
  @description_max 1000
  @location_max 100

  # On the name while a poll is open on the session's day.
  @pending " (day to be decided)"

  @doc "What a session needs loaded."
  def loads,
    do: [
      :going_count,
      :interested_count,
      :day_pending?,
      venue: [:name, :address],
      host: [:display_name]
    ]

  @doc "The scheduled event, as `POST`ed."
  @spec event(map(), map()) :: map()
  def event(session, guild) do
    %{
      name: title(session, @name_max),
      description: truncate(event_description(session, guild), @description_max),
      privacy_level: @guild_only,
      entity_type: @external,
      entity_metadata: %{location: truncate(location(session.venue), @location_max)},
      scheduled_start_time: DateTime.to_iso8601(session.starts_at),
      scheduled_end_time: DateTime.to_iso8601(session.ends_at)
    }
  end

  @doc "What `event/2` sends, as `TableTime.Discord.EventFields.baseline/1` has it."
  @spec event_fields(map(), map()) :: map()
  def event_fields(session, guild) do
    %{
      name: title(session, @name_max),
      description: truncate(event_description(session, guild), @description_max),
      location: truncate(location(session.venue), @location_max),
      starts_at: session.starts_at,
      ends_at: session.ends_at
    }
  end

  @doc """
  The session's side of fields pulled from its Discord event: the name
  without the day-pending mark, the description without our link and games.
  A field Discord only had cut short is left out: taking it back would lose
  the rest. The location is still text, for a venue to be found by.
  """
  @spec read_back(map(), map(), map()) :: map()
  def read_back(discord, session, guild) do
    Enum.reduce(discord, %{}, fn
      {:name, name}, acc ->
        if fits?(event_title(session), @name_max),
          do: Map.put(acc, :title, String.replace_suffix(name, @pending, "")),
          else: acc

      {:description, text}, acc ->
        if fits?(event_description(session, guild), @description_max),
          do: Map.put(acc, :description, description_back(text, session, guild)),
          else: acc

      {field, value}, acc ->
        Map.put(acc, field, value)
    end)
  end

  defp event_title(%{day_pending?: true} = session), do: session.title <> @pending
  defp event_title(session), do: session.title

  defp description_back(text, session, guild) do
    url = url(session, guild)

    text =
      cond do
        text == url -> ""
        String.starts_with?(text, url <> "\n\n") -> String.replace_prefix(text, url <> "\n\n", "")
        true -> text
      end

    text =
      case games(session) do
        nil -> text
        games -> text |> String.replace_suffix("\n\n" <> games, "") |> drop_if(games)
      end

    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  defp drop_if(text, games), do: if(text == games, do: "", else: text)

  @doc "The session message, with Join, Leave and Host this while they make sense."
  @spec message(map(), map()) :: map()
  def message(session, guild) do
    %{
      embeds: [embed(session, guild)],
      components: components(session),
      allowed_mentions: %{parse: []}
    }
  end

  @doc """
  Asks the channel for a host for a night nobody hosts, with the night's
  buttons. A reply to the night's message when it has one.
  """
  @spec nudge_message(map(), map()) :: map()
  def nudge_message(session, guild) do
    going =
      case session.going_count do
        0 -> "and nobody has joined"
        n -> "#{n} going"
      end

    content =
      "Nobody is hosting [#{in_link(session.title)}](<#{url(session, guild)}>) on " <>
        "<t:#{DateTime.to_unix(session.starts_at)}:F> yet, #{going}. Can you host it?"

    message = %{
      content: truncate(content, 2000),
      components: components(session),
      allowed_mentions: %{parse: []}
    }

    case session.discord_message_id do
      nil ->
        message

      id ->
        Map.put(message, :message_reference, %{
          message_id: to_string(id),
          fail_if_not_exists: false
        })
    end
  end

  @doc "`text` for a link's text: Discord has no way to escape brackets in it."
  @spec in_link(String.t()) :: String.t()
  def in_link(text),
    do: text |> truncate(100) |> String.replace("[", "(") |> String.replace("]", ")")

  @doc "The session's page."
  @spec url(map(), map()) :: String.t()
  defdelegate url(session, guild), to: TableTimeWeb.Links, as: :session

  @doc "Cuts `text` to `limit` UTF-16 code units, which is how Discord counts."
  @spec truncate(String.t(), pos_integer()) :: String.t()
  def truncate(text, limit) do
    if fits?(text, limit), do: text, else: take(text, limit - 1) <> "…"
  end

  @doc "Whether `text` is within `limit`, as Discord counts."
  @spec fits?(String.t(), non_neg_integer()) :: boolean()
  def fits?(text, limit), do: size(text) <= limit

  defp take(text, limit) do
    text
    |> String.graphemes()
    |> Enum.reduce_while({[], 0}, fn grapheme, {taken, used} ->
      used = used + size(grapheme)
      if used > limit, do: {:halt, {taken, used}}, else: {:cont, {[grapheme | taken], used}}
    end)
    |> then(fn {taken, _} -> taken |> Enum.reverse() |> Enum.join() end)
  end

  defp size(text), do: div(byte_size(:unicode.characters_to_binary(text, :utf8, :utf16)), 2)

  # While a poll is open on the session's day, its date is only a placeholder.
  defp title(%{day_pending?: true} = session, limit),
    do: truncate(session.title, limit - size(@pending)) <> @pending

  defp title(session, limit), do: truncate(session.title, limit)

  defp event_description(session, guild) do
    link = url(session, guild)
    details = [session.description, games(session)] |> Enum.reject(&(&1 in [nil, ""]))

    # The link comes first, so that a long description can't cut it off.
    Enum.join([link | details], "\n\n")
  end

  defp embed(session, guild) do
    %{
      title: title(session, 256),
      url: url(session, guild),
      description: truncate(session.description || "", 2000),
      color: if(session.status == :cancelled, do: 0x999999, else: 0x2A9D8F),
      fields:
        [
          status_field(session),
          %{name: "When", value: times(session)},
          %{name: "Where", value: truncate(location(session.venue), 1024)},
          %{name: "Host", value: host(session)},
          games_field(session),
          %{name: "Players", value: counts(session)}
        ]
        |> Enum.reject(&is_nil/1)
    }
  end

  defp host(%{host: nil} = session),
    do: if(components(session) == [], do: "Nobody", else: "Nobody yet: press Host this")

  defp host(session), do: truncate(session.host.display_name, 1024)

  defp status_field(%{status: :cancelled}), do: %{name: "Status", value: "Cancelled"}
  defp status_field(_session), do: nil

  # Discord shows these in each reader's own time zone.
  defp times(session) do
    "<t:#{DateTime.to_unix(session.starts_at)}:F> – <t:#{DateTime.to_unix(session.ends_at)}:t>"
  end

  defp location(%{address: address} = venue) when address in [nil, ""], do: venue.name
  defp location(venue), do: "#{venue.name}, #{venue.address}"

  defp games(%{planned_games: []}), do: nil
  defp games(%{planned_games: games}), do: Enum.join(games, ", ")

  defp games_field(session) do
    case games(session) do
      nil -> nil
      games -> %{name: "Planned games", value: truncate(games, 1024)}
    end
  end

  defp counts(session) do
    going =
      if session.capacity,
        do: "#{session.going_count}/#{session.capacity}",
        else: session.going_count

    "#{going} going · #{session.interested_count} interested"
  end

  defp components(session) do
    if session.status == :scheduled and
         DateTime.compare(session.ends_at, DateTime.utc_now()) == :gt do
      full? = session.capacity != nil and session.going_count >= session.capacity

      host =
        if session.host_id, do: [], else: [button("host:#{session.id}", "Host this", 1, false)]

      [
        %{
          type: 1,
          components:
            [
              button("join:#{session.id}", if(full?, do: "Full", else: "Join"), 3, full?),
              button("leave:#{session.id}", "Leave", 2, false)
            ] ++ host
        }
      ]
    else
      []
    end
  end

  defp button(custom_id, label, style, disabled?),
    do: %{type: 2, style: style, label: label, custom_id: custom_id, disabled: disabled?}
end
