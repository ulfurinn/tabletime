defmodule TableTime.Discord.Announcement do
  @moduledoc """
  The messages telling people on Discord about a late change: what's different
  from what they were last told, mentioning everyone concerned.
  """

  alias TableTime.Discord.Payloads

  # Discord allows 100 mentions and 2000 characters a message.
  @mentions 60
  @text 500

  @type message :: %{content: String.t(), allowed_mentions: %{users: [String.t()]}}

  @doc """
  The messages, none if nothing differs or there's nobody to tell. The session
  needs its venue loaded; `old_venue` is the one last announced, if it still
  exists.
  """
  @spec messages(map(), map() | nil, [integer()]) :: [message()]
  def messages(session, old_venue, discord_ids) do
    case changes(session, old_venue) do
      [] ->
        []

      changes ->
        title = Payloads.truncate(session.title, 100)
        text = Payloads.truncate("**#{title}**: " <> Enum.join(changes, " "), @text)

        for ids <- Enum.chunk_every(discord_ids, @mentions) do
          %{
            content: text <> "\n" <> Enum.map_join(ids, " ", &"<@#{&1}>"),
            allowed_mentions: %{users: Enum.map(ids, &to_string/1)}
          }
        end
    end
  end

  defp changes(%{status: :cancelled, announced_status: :cancelled}, _old_venue), do: []

  defp changes(%{status: :cancelled} = session, _old_venue),
    do: ["this session is cancelled. It was #{times(session.starts_at, session.ends_at)}."]

  defp changes(session, old_venue) do
    Enum.reject([time_change(session), venue_change(session, old_venue)], &is_nil/1)
  end

  defp time_change(%{announced_starts_at: starts, announced_ends_at: ends} = session) do
    if session.starts_at != starts or session.ends_at != ends do
      "new time #{times(session.starts_at, session.ends_at)}, was #{times(starts, ends)}."
    end
  end

  defp venue_change(%{venue_id: id, announced_venue_id: id}, _old_venue), do: nil

  defp venue_change(session, old_venue) do
    was = if old_venue, do: ", was #{Payloads.truncate(old_venue.name, 80)}", else: ""
    "new venue #{Payloads.truncate(session.venue.name, 80)}#{was}."
  end

  defp times(starts, ends),
    do: "<t:#{DateTime.to_unix(starts)}:F> – <t:#{DateTime.to_unix(ends)}:t>"
end
