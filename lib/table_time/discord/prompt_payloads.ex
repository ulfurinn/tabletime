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
