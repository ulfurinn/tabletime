defmodule TableTime.Discord.Adoption do
  @moduledoc """
  Takes over an event someone made on Discord by hand, once **Manage it** has
  been pressed: the `:adopt` job of `TableTime.Scheduling.EventPrompt`.

  The event is read again, as it may have changed or gone. The bot then makes
  a harmless edit to it, its own name again, which tells whether Discord lets
  it edit someone else's event (Manage Events). The event's creator hosts, or
  whoever pressed if the creator has left the server; the location finds or
  makes a venue. The session and the prompt's new state are written
  together, and the session's sync takes over the prompt's message.

  A session already holding the event means a run got this far before:
  the prompt is only marked as done.
  """

  require Ash.Query
  require Logger

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Event
  alias TableTime.Discord.EventFields
  alias TableTime.Discord.Identity
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.VenueMatch
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.Session

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(prompt_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active?,
         {:ok, %{status: :adopting} = prompt} <-
           Ash.get(EventPrompt, prompt_id, tenant: guild, authorize?: false, load: [:pressed_by]) do
      adopt(prompt, guild)
    else
      _ -> :ok
    end
    |> case do
      {:error, %Error{retry_after: seconds}} when is_integer(seconds) -> {:snooze, seconds}
      other -> other
    end
  end

  defp adopt(prompt, guild) do
    with {:ok, fields} <- fetch(prompt, guild),
         :new <- existing(prompt, guild, fields),
         :ok <- eligible(prompt, guild, fields),
         :ok <- probe(prompt, guild, fields),
         {:ok, host} <- host(prompt, guild, fields) do
      create(prompt, guild, fields, host)
    else
      {:done, result} -> result
      {:error, error} -> {:error, error}
    end
  end

  defp fetch(prompt, guild) do
    case API.get_event(guild.discord_id, prompt.discord_event_id) do
      {:ok, event} -> {:ok, EventFields.from_rest(event)}
      {:error, error} -> failed(error, prompt, guild)
    end
  end

  defp existing(prompt, guild, fields) do
    case session(guild, fields.id) do
      nil -> :new
      session -> {:done, adopted(prompt, guild, session)}
    end
  end

  defp eligible(prompt, guild, fields) do
    if EventPrompt.eligible?(fields, DateTime.utc_now()) do
      :ok
    else
      prompt |> update!(guild, :wait) |> update!(guild, :request_sync)
      {:done, :ok}
    end
  end

  defp probe(prompt, guild, fields) do
    case API.update_event(guild.discord_id, fields.id, %{name: fields.name}) do
      {:ok, _} ->
        :ok

      {:error, %Error{kind: :permanent, status: 403}} ->
        update!(prompt, guild, :missing_permission)
        {:done, :ok}

      {:error, error} ->
        failed(error, prompt, guild)
    end
  end

  defp host(prompt, guild, fields) do
    case API.member(guild.discord_id, fields.creator_id) do
      {:ok, member} -> {:ok, Identity.actor(guild, Identity.from_rest(member["user"], member))}
      {:error, %Error{kind: :gone}} -> {:ok, prompt.pressed_by}
      {:error, error} -> failed(error, prompt, guild)
    end
  end

  defp create(prompt, guild, fields, host) do
    venue = VenueMatch.find_or_create(guild, fields.location)
    baseline = EventFields.baseline(fields)

    params = %{
      title: fields.name,
      description: if(fields.description == "", do: nil, else: fields.description),
      host_id: host && host.id,
      starts_at: fields.starts_at,
      ends_at: fields.ends_at,
      venue_id: venue.id,
      discord_event_id: fields.id,
      discord_event_name: baseline.name,
      discord_event_description: baseline.description,
      discord_event_location: baseline.location,
      discord_event_starts_at: baseline.starts_at,
      discord_event_ends_at: baseline.ends_at,
      discord_message_id: prompt.discord_message_id,
      discord_channel_id: prompt.discord_channel_id
    }

    Ash.transact([Session, EventPrompt], fn ->
      session =
        Session
        |> Ash.Changeset.for_create(:adopt, params, tenant: guild, authorize?: false)
        |> Ash.create!()

      update!(prompt, guild, :mark_adopted, %{session_id: session.id})
      session
    end)
    |> case do
      {:ok, session} ->
        AshOban.run_trigger(session, :reconcile_interest)
        :ok

      # Made meanwhile by another run.
      {:error, error} ->
        case session(guild, fields.id) do
          nil -> {:error, error}
          session -> adopted(prompt, guild, session)
        end
    end
  end

  defp adopted(prompt, guild, session) do
    update!(prompt, guild, :mark_adopted, %{session_id: session.id})
    :ok
  end

  defp failed(error, prompt, guild) do
    cond do
      Event.gone?(error) ->
        update!(prompt, guild, :close)
        {:done, :ok}

      error.kind == :retry ->
        {:error, error}

      # Refused for good: it can be pressed again.
      true ->
        Logger.warning(
          "Discord refused taking over event #{prompt.discord_event_id} of guild " <>
            "#{guild.id}: " <> Exception.message(error)
        )

        update!(prompt, guild, :adoption_failed, %{error: error})
        {:done, :ok}
    end
  end

  defp session(guild, event_id) do
    Session
    |> Ash.Query.filter(discord_event_id == ^event_id)
    |> Ash.read_one!(tenant: guild, authorize?: false)
  end

  defp update!(prompt, guild, action, params \\ %{}),
    do: MessageSync.update!(prompt, guild, action, params)
end
