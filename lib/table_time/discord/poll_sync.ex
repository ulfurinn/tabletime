defmodule TableTime.Discord.PollSync do
  @moduledoc """
  Makes Discord show a date poll as it is now: its message in the booking
  channel, with a button per day and the votes so far, or once it's closed,
  how it ended.

  Like `TableTime.Discord.SessionSync`, and through the same
  `TableTime.Discord.MessageSync`: it sends the whole message, marks as
  synced the version it read, and logs a refusal from Discord rather than
  retrying it.

  The message is posted as a reply to the session's message when there is
  one in the same channel. A poll that closed before it was ever posted isn't
  posted at all.
  """

  alias TableTime.Discord.Error
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.PollPayloads
  alias TableTime.Scheduling
  alias TableTime.Scheduling.DatePoll

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(poll_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, poll} <- load(poll_id, guild),
         # Jobs run the action without checking the trigger's condition again.
         true <- poll.sync_version > poll.discord_synced_version do
      sync(poll, guild)
    else
      _ -> :ok
    end
  end

  defp load(poll_id, guild) do
    Ash.get(DatePoll, poll_id,
      tenant: guild,
      authorize?: false,
      load: [options: [:starts_at, :vote_count], decided_option: [:starts_at], session: [:venue]]
    )
  end

  defp sync(poll, guild) do
    message = PollPayloads.message(poll, poll.session, guild)

    case MessageSync.sync(poll, guild, message,
           label: "date poll",
           post?: poll.status == :open,
           on_post: reply_to(poll.session, guild)
         ) do
      {:ok, synced} ->
        MessageSync.update!(synced, guild, :mark_synced, %{version: poll.sync_version})
        :ok

      {:error, %Error{retry_after: seconds}} when is_integer(seconds) ->
        {:snooze, seconds}

      {:error, error} ->
        {:error, error}
    end
  end

  # A reply only works within a channel.
  defp reply_to(%{discord_message_id: id} = session, guild)
       when id != nil and session.discord_channel_id == guild.booking_channel_id,
       do: %{message_reference: %{message_id: to_string(id), fail_if_not_exists: false}}

  defp reply_to(_session, _guild), do: %{}
end
