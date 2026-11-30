defmodule TableTime.Discord.Handlers.Sessions do
  @moduledoc "`/tabletime sessions`: the upcoming sessions."

  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Scheduling

  @shown 10

  def handle(_interaction, %{guild: guild, actor: actor}) do
    sessions =
      Scheduling.list_upcoming_sessions!(
        actor: actor,
        tenant: guild,
        load: [:going_count, :venue],
        query: [limit: @shown]
      )

    case sessions do
      [] -> Response.message("No upcoming sessions. Book one with /tabletime book.")
      sessions -> sessions |> Enum.map_join("\n", &line(&1, guild)) |> Response.message()
    end
  end

  # Short enough that ten of them fit in a message.
  defp line(session, guild) do
    title = Payloads.truncate(session.title, 60)
    venue = Payloads.truncate(session.venue.name, 30)

    "[#{title}](<#{Payloads.url(session, guild)}>) · " <>
      "<t:#{DateTime.to_unix(session.starts_at)}:F> · #{venue} · #{session.going_count} going"
  end
end
