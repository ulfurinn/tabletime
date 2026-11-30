defmodule TableTime.Discord.Bot do
  @moduledoc """
  The Discord bot's processes. They run on one node only (`BOT_ENABLED=true`):
  a second gateway connection with the same token would receive and handle
  every event again.
  """

  require Logger

  @intents [:guilds, :guild_scheduled_events]

  @doc "The children to supervise on this node: none when it isn't the bot."
  @spec children(boolean(), String.t() | nil) :: [{module(), term()}]
  def children(false, _token), do: []

  def children(true, token) when token in [nil, ""] do
    Logger.warning("The Discord bot isn't started: DISCORD_TOKEN is not set")
    []
  end

  def children(true, token) do
    [
      {Nostrum.Bot,
       %{
         consumer: TableTime.Discord.Consumer,
         intents: @intents,
         wrapped_token: fn -> token end
       }}
    ]
  end
end
