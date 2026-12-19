defmodule TableTime.Discord.EventWatch do
  @moduledoc """
  Hears of scheduled events being created or edited on Discord.

  A session's own event that no longer matches what the session last agreed
  with Discord on asks for a sync, which reads the event and takes the edit.
  One that does match is our own edit coming back, and is ignored.

  Any other event may be one made by hand, to ask about: see
  `TableTime.Scheduling.EventPrompt`.
  """

  alias TableTime.Discord.EventFields
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt

  @spec changed(integer(), map()) :: :ok
  def changed(guild_discord_id, event) do
    with {:ok, guild} <- Scheduling.get_guild_by_discord_id(guild_discord_id, authorize?: false) do
      fields = EventFields.from_gateway(event)

      case Scheduling.get_scheduled_session_for_event!(fields.id,
             tenant: guild,
             authorize?: false
           ) do
        nil -> sighted(guild, fields.id)
        session -> session_changed(session, guild, fields)
      end
    end

    :ok
  end

  defp session_changed(session, guild, fields) do
    if EventFields.session_baseline(session) != EventFields.baseline(fields) do
      Scheduling.request_session_sync!(session, tenant: guild, authorize?: false)
    end

    :ok
  end

  # Not a session's: perhaps one to ask about. The prompt's sync reads the
  # event and decides.
  defp sighted(guild, event_id) do
    opts = [tenant: guild, authorize?: false]
    prompt = Scheduling.record_sighted_event!(event_id, opts)

    unless EventPrompt.final?(prompt), do: Scheduling.request_event_prompt_sync!(prompt, opts)

    :ok
  end
end
