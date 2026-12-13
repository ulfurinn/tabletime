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

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.PollPayloads
  alias TableTime.Scheduling
  alias TableTime.Scheduling.DatePoll
  alias TableTime.Scheduling.DatePollVote

  require Ash.Query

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
        with :ok <- announce(poll, synced, guild) do
          MessageSync.update!(synced, guild, :mark_synced, %{version: poll.sync_version})
          :ok
        end

      error ->
        error
    end
    |> case do
      {:error, %Error{retry_after: seconds}} when is_integer(seconds) -> {:snooze, seconds}
      other -> other
    end
  end

  ## The announcement

  # Once, after the poll message shows the decision. Whatever happens, a poll
  # is announced only once: a refusal is logged and not retried, and the nonce
  # keeps a retry after a lost response from posting it twice.
  # A session cancelled (or over) since: the decision is no longer news, and
  # its own message says what became of it.
  defp announce(%{status: :decided, announced?: false, session: %{status: status}}, synced, guild)
       when status != :scheduled do
    MessageSync.update!(synced, guild, :mark_announced, %{})
    :ok
  end

  defp announce(%{status: :decided, announced?: false} = poll, synced, guild) do
    session =
      Ash.load!(poll.session, [:host, participants: :user], tenant: guild, authorize?: false)

    going = Enum.map(session.participants, & &1.user)
    going_ids = MapSet.new(going, & &1.id)

    left_out =
      DatePollVote
      |> Ash.Query.filter(
        option_id == ^poll.decided_option_id and user_id not in ^MapSet.to_list(going_ids)
      )
      |> Ash.count!(tenant: guild, authorize?: false)

    message =
      poll
      |> PollPayloads.decision(session, going ++ host(poll, session), left_out, guild)
      |> Map.merge(reply_to_poll(synced))
      |> then(
        &Map.merge(&1, %{nonce: MessageSync.nonce(poll, :announcement), enforce_nonce: true})
      )

    case API.create_message(synced.discord_channel_id || guild.booking_channel_id, message) do
      {:ok, _} ->
        MessageSync.update!(synced, guild, :mark_announced, %{})
        :ok

      {:error, error} ->
        with {:ok, _} <- MessageSync.refused(error, poll, guild, "date poll announcement") do
          MessageSync.update!(synced, guild, :mark_announced, %{})
          :ok
        end
    end
  end

  defp announce(_poll, _synced, _guild), do: :ok

  # The host knows of their own decision. The deadline decides for nobody.
  defp host(%{decided_by_id: by}, %{host: host}) when host != nil and by != host.id, do: [host]
  defp host(_poll, _session), do: []

  defp reply_to_poll(%{discord_message_id: id}) when id != nil,
    do: %{message_reference: %{message_id: to_string(id), fail_if_not_exists: false}}

  defp reply_to_poll(_poll), do: %{}

  # A reply only works within a channel.
  defp reply_to(%{discord_message_id: id} = session, guild)
       when id != nil and session.discord_channel_id == guild.booking_channel_id,
       do: %{message_reference: %{message_id: to_string(id), fail_if_not_exists: false}}

  defp reply_to(_session, _guild), do: %{}
end
