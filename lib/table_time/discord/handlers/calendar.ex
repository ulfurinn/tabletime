defmodule TableTime.Discord.Handlers.Calendar do
  @moduledoc "`/tabletime calendar`: the links of the user's and the server's calendar feeds."

  alias TableTime.Discord.Response
  alias TableTimeWeb.Links

  def handle(_interaction, %{guild: guild, actor: actor}) do
    Response.message("""
    **Your sessions**, hosting and going, in all your servers. Keep these links to yourself: \
    anyone who has them can see your sessions.
    #{links(Links.user_feed(actor))}

    **All sessions in this server.** Share these only with its members.
    #{links(Links.guild_feed(guild))}

    Calendar apps may take a day to show a change. Last-minute changes are announced here on Discord.\
    """)
  end

  # In code, which Discord doesn't make a link of: it would fetch the feed to
  # preview it.
  defp links(feed) do
    "For calendar apps: `#{feed.webcal}`\n" <>
      "Or, for Proton / Outlook web and Google Calendar: `#{feed.https}`"
  end
end
