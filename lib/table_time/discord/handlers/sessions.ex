defmodule TableTime.Discord.Handlers.Sessions do
  @moduledoc "`/tabletime sessions`: the upcoming sessions."

  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTimeWeb.Links

  @shown 10

  def handle(_interaction, %{guild: guild, actor: actor}) do
    sessions =
      Scheduling.list_upcoming_sessions!(
        actor: actor,
        tenant: guild,
        load: [:going_count, :venue]
      )

    case sessions do
      [] -> Response.message("No upcoming sessions. Book one with /tabletime book.")
      sessions -> sessions |> list(guild) |> Response.message()
    end
  end

  # A message has room for about ten; the rest are on the web.
  defp list(sessions, guild) do
    sessions
    |> Enum.take(@shown)
    |> Enum.map(&line(&1, guild))
    |> fit(length(sessions), guild)
  end

  defp fit(lines, total, guild) do
    rest =
      case total - length(lines) do
        0 -> []
        more -> ["… and [#{more} more](<#{Links.guild(guild)}>)"]
      end

    text = Enum.join(lines ++ rest, "\n")

    if Payloads.fits?(text, Response.message_max()),
      do: text,
      else: lines |> Enum.drop(-1) |> fit(total, guild)
  end

  defp line(session, guild) do
    title = session.title |> Payloads.truncate(60) |> in_link()
    venue = Payloads.truncate(session.venue.name, 30)

    "[#{title}](<#{Payloads.url(session, guild)}>) · " <>
      "<t:#{DateTime.to_unix(session.starts_at)}:F> · #{venue} · #{session.going_count} going"
  end

  # Discord has no way to escape brackets in a link's text.
  defp in_link(text), do: String.replace(text, ["[", "]"], &%{"[" => "(", "]" => ")"}[&1])
end
