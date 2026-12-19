defmodule TableTime.Discord.PromptSync do
  @moduledoc """
  Keeps the question about an event made by hand in line with the event:
  reads the event again, decides whether it can still be a session, and
  posts, edits or deletes the prompt to match.

  Like `TableTime.Discord.SessionSync`, it marks as synced the version it
  read, and logs a refusal from Discord rather than retrying it.
  """

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Event
  alias TableTime.Discord.EventFields
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.PromptPayloads
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt

  @label "event prompt"

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(prompt_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, prompt} <- Scheduling.get_event_prompt(prompt_id, tenant: guild, authorize?: false),
         true <- prompt.sync_version > prompt.discord_synced_version do
      version = prompt.sync_version

      case sync(prompt, guild) do
        {:ok, prompt} ->
          update!(prompt, guild, :mark_synced, %{version: version})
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

  defp sync(%{status: status} = prompt, guild) when status in [:waiting, :open] do
    case API.get_event(guild.discord_id, prompt.discord_event_id) do
      {:ok, event} ->
        fields = EventFields.from_rest(event)
        prompt = snapshot(prompt, guild, fields)

        cond do
          Scheduling.get_session_for_event!(fields.id, tenant: guild, authorize?: false) ->
            prompt |> update!(guild, :close) |> sync(guild)

          EventPrompt.eligible?(fields, DateTime.utc_now()) ->
            prompt |> to(guild, :open) |> show(guild)

          true ->
            prompt |> to(guild, :wait) |> hide(guild)
        end

      {:error, error} ->
        if Event.gone?(error),
          do: prompt |> update!(guild, :close) |> sync(guild),
          else: MessageSync.refused(error, prompt, guild, @label)
    end
  end

  defp sync(%{status: :adopting} = prompt, guild), do: show(prompt, guild)

  defp sync(prompt, guild), do: hide(prompt, guild)

  # A line on a list has no message of its own: the list shows it.
  defp show(%{list_id: nil} = prompt, guild),
    do: MessageSync.sync(prompt, guild, PromptPayloads.prompt(prompt, guild), label: @label)

  defp show(prompt, guild), do: list_changed(prompt, guild)

  defp hide(%{list_id: nil} = prompt, guild), do: MessageSync.delete(prompt, guild, @label)
  defp hide(prompt, guild), do: list_changed(prompt, guild)

  defp list_changed(prompt, guild) do
    opts = [tenant: guild, authorize?: false]

    prompt.list_id
    |> Scheduling.get_prompt_list!(opts)
    |> Scheduling.request_prompt_list_sync!(opts)

    {:ok, prompt}
  end

  defp snapshot(prompt, guild, fields) do
    update!(prompt, guild, :record_snapshot, %{
      creator_discord_id: fields.creator_id,
      name: fields.name,
      location: fields.location,
      starts_at: fields.starts_at,
      ends_at: fields.ends_at
    })
  end

  defp to(%{status: :open} = prompt, _guild, :open), do: prompt
  defp to(%{status: :waiting} = prompt, _guild, :wait), do: prompt
  defp to(prompt, guild, action), do: update!(prompt, guild, action)

  defp update!(prompt, guild, action, params \\ %{}),
    do: MessageSync.update!(prompt, guild, action, params)
end
