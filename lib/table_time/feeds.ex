defmodule TableTime.Feeds do
  @moduledoc """
  The calendar feeds people subscribe to: a server's sessions, or one user's
  across their servers. Whoever has a feed's token may read it.

  Feeds are cut off 30 days after sessions end, as Proton limits their size.
  A cancelled session stays for 48 hours after it was cancelled, marked as
  cancelled, as calendars may otherwise keep showing it; then it's dropped
  too. The 48 hours are set at compile time:

      config :table_time, TableTime.Feeds, cancelled_kept_for_hours: 48
  """

  alias TableTime.Accounts
  alias TableTime.Feeds.ICS
  alias TableTime.Scheduling
  alias TableTimeWeb.Links

  # See `TableTime.RandomToken`.
  @token ~r/\A[A-Za-z0-9_-]{43}\z/

  # Only a missing one is `:error`. Any other failure raises: calendars may
  # give up on a feed that they're told is missing.
  @lookup [authorize?: false, not_found_error?: false]

  @doc "The feed of the server with this token."
  @spec guild(String.t()) :: {:ok, String.t()} | :error
  def guild(token) do
    with true <- token =~ @token,
         %{active?: true} = guild <- Scheduling.get_guild_by_ics_token!(token, @lookup) do
      events =
        [tenant: guild, authorize?: false, load: [:venue, :day_pending?]]
        |> Scheduling.list_calendar_sessions!()
        |> Enum.map(&event(&1, guild, title(&1, guild, [])))

      {:ok, ICS.encode(%{name: guild.name, events: events})}
    else
      _ -> :error
    end
  end

  @doc """
  The feed of the user with this token: what they host and go to, and with
  `interested?` what they're interested in, in the servers they're in now.
  `guild` is the ID of the only server to include.
  """
  @spec user(String.t(), %{guild: String.t() | nil, interested?: boolean()}) ::
          {:ok, String.t()} | :error
  def user(token, %{guild: guild_id, interested?: interested?}) do
    with true <- token =~ @token,
         %{} = user <- Accounts.get_user_by_ics_token!(token, @lookup) do
      all_guilds = Scheduling.list_guilds!(actor: user)
      guilds = if guild_id, do: Enum.filter(all_guilds, &(&1.id == guild_id)), else: all_guilds

      # Server by server, as the user, so that each server's own policies and
      # tenancy decide what they see.
      events =
        for guild <- guilds, session <- sessions(user, guild, interested?) do
          event(session, guild, title(session, guild, guilds))
        end

      {:ok, ICS.encode(%{name: name(guild_id, guilds), events: events})}
    else
      _ -> :error
    end
  end

  defp sessions(user, guild, interested?) do
    Scheduling.list_my_calendar_sessions!(%{interested?: interested?},
      actor: user,
      tenant: guild,
      load: [:venue, :day_pending?]
    )
  end

  # Which servers the user is in doesn't change with every booking, so nor do
  # the titles.
  defp title(session, guild, guilds),
    do: session.title |> in_guild(guild, guilds) |> pending(session)

  defp in_guild(title, guild, [_, _ | _]), do: "#{title} (#{guild.name})"
  defp in_guild(title, _guild, _guilds), do: title

  # The session's day is open to a vote, so its time is only a placeholder.
  defp pending(title, %{day_pending?: true}), do: title <> " (day to be decided)"
  defp pending(title, _session), do: title

  defp name(nil, _guilds), do: "Table Time"
  defp name(_guild_id, [guild]), do: "Table Time: #{guild.name}"
  defp name(_guild_id, []), do: "Table Time"

  # The same until the session itself changes: no time of reading, and no
  # counts of people.
  defp event(session, guild, title) do
    link = Links.session(session, guild)

    %{
      # Never the host name: with another UID, calendars would take every
      # event for a new one.
      uid: "#{session.id}@tabletime",
      stamp: session.calendar_changed_at,
      starts_at: session.starts_at,
      ends_at: session.ends_at,
      created_at: session.inserted_at,
      changed_at: session.calendar_changed_at,
      sequence: session.calendar_sequence,
      status: if(session.status == :cancelled, do: :cancelled, else: :confirmed),
      summary: title,
      location: location(session.venue),
      description: description(session, link),
      url: link
    }
  end

  defp location(venue) do
    [venue.name, venue.address] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(", ")
  end

  # Calendars may show a change hours late.
  defp description(session, link) do
    [
      session.description,
      games(session),
      link <> "\nLast-minute changes are announced on Discord"
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp games(%{planned_games: []}), do: nil
  defp games(%{planned_games: games}), do: "Planned games: " <> Enum.join(games, ", ")
end
