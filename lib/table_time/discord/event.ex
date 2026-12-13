defmodule TableTime.Discord.Event do
  @moduledoc """
  What becomes of a session's Discord event on Discord's side.

  Deleting or cancelling the event there cancels the session. It takes Manage
  Events, so whoever does it may moderate the session here too; Discord
  doesn't say who it was. An event that has begun only ends, though, whether
  by itself or by hand, and its session goes on.
  """

  require Ash.Query

  alias TableTime.Discord.Error
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.Session

  # https://discord.com/developers/docs/topics/opcodes-and-status-codes
  @unknown_event 10_070

  @doc "Whether a call failed because the event doesn't exist (any more)."
  @spec gone?(Error.t()) :: boolean()
  def gone?(%Error{kind: :gone, code: @unknown_event}), do: true
  def gone?(_error), do: false

  @doc """
  Whether the event has begun. That goes by the start Discord knows: the
  session may have been moved since, and Discord won't move a begun event.
  """
  @spec begun?(Session.t()) :: boolean()
  def begun?(session) do
    starts_at = session.discord_event_starts_at || session.starts_at
    DateTime.compare(starts_at, DateTime.utc_now()) != :gt
  end

  @doc """
  Someone deleted or cancelled an event on Discord, or the bot did. If it was
  being asked about, the prompt goes away.
  """
  @spec removed(integer(), integer()) :: :ok
  def removed(guild_discord_id, event_id) do
    with {:ok, guild} <- Scheduling.get_guild_by_discord_id(guild_discord_id, authorize?: false) do
      with %Session{} = session <- scheduled(guild, event_id),
           do: unless(begun?(session), do: cancel_session(session, guild))

      close_prompt(guild, event_id)
    end

    :ok
  end

  defp close_prompt(guild, event_id) do
    EventPrompt
    |> Ash.Query.filter(discord_event_id == ^event_id and status in [:waiting, :open, :adopting])
    |> Ash.read_one!(tenant: guild, authorize?: false)
    |> case do
      nil ->
        :ok

      prompt ->
        prompt
        |> Ash.Changeset.for_update(:close, %{}, tenant: guild, authorize?: false)
        |> Ash.update!()
    end
  end

  @doc "Cancels the session of an event that's gone, and forgets the event."
  @spec cancel_session(Session.t(), map()) :: :ok
  def cancel_session(session, guild) do
    opts = [tenant: guild, authorize?: false]
    session = forget(session, guild)

    # Someone else may have cancelled it just now.
    case Scheduling.cancel_session(session, opts) do
      {:ok, _} -> :ok
      {:error, %Ash.Error.Invalid{}} -> :ok
    end
  end

  @doc "Drops the link to an event that's over or gone."
  @spec forget(Session.t(), map()) :: Session.t()
  def forget(session, guild) do
    session
    |> Ash.Changeset.for_update(
      :forget_event,
      %{},
      tenant: guild,
      authorize?: false
    )
    |> Ash.update!()
  end

  defp scheduled(guild, event_id) do
    Session
    |> Ash.Query.filter(discord_event_id == ^event_id and status == :scheduled)
    |> Ash.read_one!(tenant: guild, authorize?: false)
  end
end
