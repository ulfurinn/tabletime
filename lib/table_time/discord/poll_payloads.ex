defmodule TableTime.Discord.PollPayloads do
  @moduledoc """
  What a date poll looks like on Discord: a message in the booking channel
  with a button per day, labelled with the day and its votes. Once the poll
  is decided or cancelled, it says so and has no buttons.

  It mentions nobody, whatever the session's title or venue says.
  """

  alias TableTime.Discord.Payloads
  alias TableTimeWeb.PollFormat

  @row 5

  @doc """
  The poll message, for `poll` with its options' `:starts_at` and
  `:vote_count` loaded, and its `decided_option`'s `:starts_at`, and
  `session` with its venue.
  """
  @spec message(map(), map(), map()) :: map()
  def message(poll, session, guild) do
    title = "**[#{Payloads.in_link(session.title)}](<#{Payloads.url(session, guild)}>)**"

    %{
      content: Payloads.truncate(Enum.join([title | lines(poll, session)], "\n"), 2000),
      components: components(poll),
      allowed_mentions: %{parse: []}
    }
  end

  # Discord shows these in each reader's own time zone.
  defp lines(%{status: :open} = poll, session) do
    [
      "Day to be decided · <t:#{DateTime.to_unix(session.starts_at)}:t> at #{venue(session)}",
      "Vote for every day you can make. Voting closes <t:#{DateTime.to_unix(poll.closes_at)}:R>."
    ]
  end

  defp lines(%{status: :decided} = poll, session) do
    ["Decided: <t:#{DateTime.to_unix(poll.decided_option.starts_at)}:F> at #{venue(session)}"]
  end

  defp lines(_poll, _session), do: ["Cancelled: no day was decided by vote."]

  defp venue(session), do: Payloads.truncate(session.venue.name, 100)

  defp components(%{status: :open} = poll) do
    poll.options
    |> Enum.map(&button/1)
    |> Enum.chunk_every(@row)
    |> Enum.map(&%{type: 1, components: &1})
  end

  defp components(_poll), do: []

  defp button(option) do
    %{
      type: 2,
      style: 2,
      label: "#{PollFormat.day(option.date)} · #{option.vote_count}",
      custom_id: "vote:#{option.id}"
    }
  end
end
