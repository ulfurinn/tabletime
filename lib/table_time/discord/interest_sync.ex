defmodule TableTime.Discord.InterestSync do
  @moduledoc """
  Copies "Interested" on a session's Discord event to Table Time.

  Events only say that something changed, and can be handled out of order or
  missed, so each one asks for a run that fetches the whole list and applies
  the difference.
  """

  require Ash.Query

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Event
  alias TableTime.Discord.Identity
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  # Long enough for a burst to become one run, and for a run under way (which
  # may have read the old list) to finish first.
  @delay 2

  @doc "Asks for a run for the session with this event, if it's one of ours."
  @spec request(integer(), integer()) :: :ok
  def request(guild_discord_id, event_id) do
    with {:ok, guild} <- Scheduling.get_guild_by_discord_id(guild_discord_id, authorize?: false),
         [session] <- sessions(guild, Ash.Query.filter(Session, discord_event_id == ^event_id)) do
      enqueue(session)
    else
      _ -> :ok
    end
  end

  @doc "Asks for a run for every upcoming session of a guild."
  @spec request_all(map()) :: :ok
  def request_all(guild) do
    for session <- sessions(guild, Ash.Query.filter(Session, not is_nil(discord_event_id))),
        do: enqueue(session)

    :ok
  end

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(session_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active?,
         [%{discord_event_id: event_id} = session] when event_id != nil <-
           sessions(guild, Ash.Query.filter(Session, id == ^session_id)),
         {:ok, entries} <- API.event_users(guild.discord_id, event_id) do
      apply_difference(session, guild, Enum.filter(entries, &member?/1))
    else
      {:error, %Error{retry_after: seconds}} when is_integer(seconds) -> {:snooze, seconds}
      {:error, %Error{kind: :retry} = error} -> {:error, error}
      {:error, %Error{} = error} -> event_removed(error, session_id, guild)
      _ -> :ok
    end
  end

  # Deleted on Discord, perhaps while the bot was away.
  defp event_removed(error, session_id, guild) do
    with true <- Event.gone?(error),
         [session] <- sessions(guild, Ash.Query.filter(Session, id == ^session_id)),
         false <- session.discord_event_id == nil or Event.begun?(session) do
      Event.cancel_session(session, guild)
    else
      _ -> :ok
    end
  end

  defp sessions(guild, query) do
    query
    |> Ash.Query.filter(status == :scheduled and ends_at > now())
    |> Ash.read!(tenant: guild, authorize?: false)
  end

  defp enqueue(session) do
    AshOban.run_trigger(session, :reconcile_interest, schedule_in: @delay)
    :ok
  end

  defp member?(entry), do: is_map(entry["member"]) and entry["user"]["bot"] != true

  defp apply_difference(session, guild, entries) do
    session_id = session.id

    interests =
      TableTime.Scheduling.Interest
      |> Ash.Query.filter(session_id == ^session_id)
      |> Ash.read!(tenant: guild, authorize?: false, load: [:user])

    there = MapSet.new(entries, &discord_id/1)
    here = MapSet.new(interests, & &1.user.discord_id)

    for entry <- entries, discord_id(entry) not in here do
      actor = Identity.actor(guild, member(entry))
      Scheduling.mark_interested!(session.id, actor: actor, tenant: guild)
    end

    # Not as the user, who may have left the server.
    for interest <- interests, interest.user.discord_id not in there do
      Scheduling.unmark_interested!(interest, tenant: guild, authorize?: false)
    end

    :ok
  end

  defp discord_id(entry), do: String.to_integer(entry["user"]["id"])

  defp member(%{"user" => user, "member" => member} = entry) do
    %{
      discord_id: discord_id(entry),
      username: user["username"],
      global_name: user["global_name"],
      avatar: user["avatar"],
      nick: member["nick"],
      roles: Enum.map(member["roles"] || [], &String.to_integer/1),
      permissions: nil
    }
  end
end
