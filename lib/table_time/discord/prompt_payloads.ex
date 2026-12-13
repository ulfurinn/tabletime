defmodule TableTime.Discord.PromptPayloads do
  @moduledoc "What the question about an event made by hand looks like on Discord."

  alias TableTime.Discord.Payloads

  @doc "The prompt, pinging the event's creator, with its two buttons while it's open."
  @spec prompt(map(), map()) :: map()
  def prompt(%{status: :adopting} = prompt, _guild) do
    %{
      content: "Setting up **#{name(prompt)}** as a session…",
      components: [],
      allowed_mentions: %{parse: []}
    }
  end

  def prompt(prompt, _guild) do
    content =
      "<@#{prompt.creator_discord_id}>, shall I manage **#{name(prompt)}** " <>
        "(#{when_and_where(prompt)}) as a session?" <> missing_permission(prompt)

    %{
      content: Payloads.truncate(content, 2000),
      components: [
        %{
          type: 1,
          components: [
            button("prompt:manage:#{prompt.id}", "Manage it", 3),
            button("prompt:dismiss:#{prompt.id}", "Not a game session", 2)
          ]
        }
      ],
      allowed_mentions: %{users: [to_string(prompt.creator_discord_id)]}
    }
  end

  # Buttons in a message, the one for all of them included.
  @list_max 24

  # Discord's limits are 4096 for an embed's description and 2000 for the
  # content; room is left for the line saying how many more there are.
  @description_max 4000
  @content_max 2000

  @doc """
  The list of events catching up found: a numbered line each, the soonest
  first, with a Manage button, and a link for those that are sessions now.
  The creators are pinged on the first post only. `nil` once nothing is
  left to show.
  """
  @spec list(map(), [map()], map()) :: map() | nil
  def list(list, prompts, guild) do
    now = DateTime.utc_now()

    asked =
      prompts
      |> Enum.filter(&(&1.status in [:open, :adopting]))
      |> Enum.sort_by(& &1.starts_at, DateTime)

    sessions =
      prompts
      |> Enum.filter(
        &(&1.status == :adopted and &1.session != nil and
            DateTime.after?(&1.session.starts_at, now))
      )

    if asked == [] and sessions == [] do
      nil
    else
      numbered = asked |> Enum.take(@list_max) |> Enum.with_index(1)

      # Lines that don't fit are shown once others are answered.
      {shown, lines} =
        numbered
        |> Enum.map(&{&1, list_line(&1)})
        |> fitting(@description_max)
        |> Enum.unzip()

      sessions =
        sessions
        |> Enum.map(&{&1, session_line(&1, guild)})
        |> fitting(@description_max - length_of(lines))
        |> Enum.map(&elem(&1, 1))

      more = length(asked) - length(shown)
      more = if more > 0, do: ["…and #{more} more, once these are answered."], else: []

      creators = asked |> Enum.map(&to_string(&1.creator_discord_id)) |> Enum.uniq()
      {content, pinged} = list_content(asked, creators)

      %{
        content: content,
        embeds: [%{description: Enum.join(lines ++ more ++ sessions, "\n")}],
        components: list_buttons(shown, list, asked != []),
        allowed_mentions: if(list.mentioned?, do: %{parse: []}, else: %{users: pinged})
      }
    end
  end

  # The longest run of lines from the start that fits, one newline each.
  defp fitting(lines, budget) do
    lines
    |> Enum.reduce_while({[], budget}, fn {_, line} = item, {taken, left} ->
      size = length_of([line])
      if size <= left, do: {:cont, {[item | taken], left - size}}, else: {:halt, {taken, left}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp length_of(lines), do: Enum.sum_by(lines, &(String.length(&1) + 1))

  defp list_content([], _creators), do: {"These events are sessions now.", []}

  # Only those mentioned are pinged.
  defp list_content(asked, creators) do
    text =
      "I found #{length(asked)} upcoming events that aren't sessions yet. " <>
        "Shall I manage any of them as sessions?"

    mentioned =
      creators
      |> Enum.map(&{&1, " <@#{&1}>"})
      |> fitting(@content_max - String.length(text))

    {text <> Enum.map_join(mentioned, &elem(&1, 1)), Enum.map(mentioned, &elem(&1, 0))}
  end

  defp list_line({prompt, n}) do
    location = if prompt.location, do: ", " <> Payloads.truncate(prompt.location, 60), else: ""

    state =
      cond do
        prompt.status == :adopting -> " (setting up…)"
        prompt.missing_permission? -> " (I need the Manage Events permission for this)"
        true -> ""
      end

    "#{n}. **#{Payloads.truncate(prompt.name || "", 60)}** · " <>
      "<t:#{DateTime.to_unix(prompt.starts_at)}:f>#{location}#{state}"
  end

  defp session_line(prompt, guild) do
    "[#{Payloads.in_link(prompt.session.title)}](#{Payloads.url(prompt.session, guild)}) " <>
      "is a session now."
  end

  defp list_buttons(shown, list, any_open?) do
    manage =
      for {prompt, n} <- shown,
          prompt.status == :open,
          do: button("prompt:manage:#{prompt.id}", "Manage #{n}", 3)

    none =
      if any_open?,
        do: [button("prompt:dismiss_list:#{list.id}", "None of these are game sessions", 2)],
        else: []

    (manage ++ none)
    |> Enum.chunk_every(5)
    |> Enum.map(&%{type: 1, components: &1})
  end

  defp missing_permission(%{missing_permission?: true}),
    do: "\nI need the Manage Events permission to manage it. Press again once I have it."

  defp missing_permission(_prompt), do: ""

  defp name(prompt), do: Payloads.truncate(prompt.name || "", 100)

  defp when_and_where(prompt) do
    times =
      "<t:#{DateTime.to_unix(prompt.starts_at)}:f>–<t:#{DateTime.to_unix(prompt.ends_at)}:t>"

    case prompt.location do
      nil -> times
      location -> "#{times}, #{location}"
    end
  end

  defp button(custom_id, label, style),
    do: %{type: 2, style: style, label: label, custom_id: custom_id}
end
