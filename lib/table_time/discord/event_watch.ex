defmodule TableTime.Discord.EventWatch do
  @moduledoc """
  Hears of scheduled events being created or edited on Discord.

  A session's own event that no longer matches what the session last agreed
  with Discord on asks for a sync, which reads the event and takes the edit.
  One that does match is our own edit coming back, and is ignored.

  Any other event may be one made by hand, to ask about: see
  `TableTime.Scheduling.EventPrompt`.
  """

  require Ash.Query

  alias TableTime.Discord.EventFields
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.Session

  @spec changed(integer(), map()) :: :ok
  def changed(guild_discord_id, event) do
    with {:ok, guild} <- Scheduling.get_guild_by_discord_id(guild_discord_id, authorize?: false) do
      fields = EventFields.from_gateway(event)

      case session(guild, fields.id) do
        nil -> sighted(guild, fields.id)
        session -> session_changed(session, guild, fields)
      end
    end

    :ok
  end

  defp session_changed(session, guild, fields) do
    if EventFields.session_baseline(session) != EventFields.baseline(fields) do
      session
      |> Ash.Changeset.for_update(:request_sync, %{}, tenant: guild, authorize?: false)
      |> Ash.update!()
    end

    :ok
  end

  # Not a session's: perhaps one to ask about. The prompt's sync reads the
  # event and decides.
  defp sighted(guild, event_id) do
    prompt =
      EventPrompt
      |> Ash.Changeset.for_create(:sighted, %{discord_event_id: event_id},
        tenant: guild,
        authorize?: false
      )
      |> Ash.create!()

    unless EventPrompt.final?(prompt) do
      prompt
      |> Ash.Changeset.for_update(:request_sync, %{}, tenant: guild, authorize?: false)
      |> Ash.update!()
    end

    :ok
  end

  defp session(guild, event_id) do
    Session
    |> Ash.Query.filter(discord_event_id == ^event_id and status == :scheduled)
    |> Ash.read_one!(tenant: guild, authorize?: false)
  end
end
