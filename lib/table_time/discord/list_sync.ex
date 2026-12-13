defmodule TableTime.Discord.ListSync do
  @moduledoc """
  Keeps a list of events made by hand (`TableTime.Scheduling.PromptList`) in
  line with its prompts: posts or edits its message, and deletes it once
  nothing is left to show. Like the other syncs, it marks as synced the
  version it read, and logs a refusal from Discord rather than retrying it.
  """

  alias TableTime.Discord.Error
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.PromptPayloads
  alias TableTime.Scheduling
  alias TableTime.Scheduling.PromptList

  @label "event list"

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(list_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, list} <-
           Ash.get(PromptList, list_id,
             tenant: guild,
             authorize?: false,
             load: [prompts: :session]
           ),
         true <- list.status == :open and list.sync_version > list.discord_synced_version do
      case sync(list, guild) do
        {:ok, synced} ->
          MessageSync.update!(synced, guild, :mark_synced, %{version: list.sync_version})
          :ok

        {:error, %Error{retry_after: seconds}} when is_integer(seconds) ->
          {:snooze, seconds}

        {:error, error} ->
          {:error, error}
      end
    else
      _ -> :ok
    end
  end

  defp sync(list, guild) do
    case PromptPayloads.list(list, list.prompts, guild) do
      nil ->
        with {:ok, list} <- MessageSync.delete(list, guild, @label),
             do: {:ok, MessageSync.update!(list, guild, :finish, %{})}

      message ->
        with {:ok, list} <- MessageSync.sync(list, guild, message, label: @label) do
          if list.mentioned? or list.discord_message_id == nil,
            do: {:ok, list},
            else: {:ok, MessageSync.update!(list, guild, :mark_mentioned, %{})}
        end
    end
  end
end
