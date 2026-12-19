defmodule TableTime.Discord.SessionSync do
  @moduledoc """
  Makes Discord show a session as it is now: its scheduled event and its
  message in the booking channel.

  It sends the whole desired state, so running it again is harmless and a
  burst of edits needs only one run. The version it read is what it marks as
  synced, so an edit made meanwhile is left for the next run. Each ID is kept
  as soon as Discord returns it, so that a retry updates what's already there.

  People are told about late changes in the thread on the message, or failing
  that in the channel.

  A refusal from Discord (no access to the channel, too many events) is
  logged and not retried: it's tried again with the next change, or when the
  server is set up again.
  """

  require Logger

  alias TableTime.Discord.Announcement
  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Event
  alias TableTime.Discord.EventFields
  alias TableTime.Discord.EventMerge
  alias TableTime.Discord.MessageSync
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.VenueMatch
  alias TableTime.Scheduling
  alias TableTime.Scheduling.{Session, Venue}

  # https://discord.com/developers/docs/resources/guild-scheduled-event
  @external 3
  @event_completed 3
  @event_cancelled 4

  # https://discord.com/developers/docs/topics/opcodes-and-status-codes
  @thread_exists 160_004

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(session_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, session} <- load(session_id, guild),
         # Jobs run the action without checking the trigger's condition again.
         true <- session.needs_discord_sync? and session.discord_visible? do
      sync(session, guild)
    else
      _ -> :ok
    end
  end

  defp load(session_id, guild) do
    Scheduling.get_session(session_id,
      tenant: guild,
      authorize?: false,
      load: [:needs_discord_sync?, :discord_visible? | Payloads.loads()]
    )
  end

  defp sync(session, guild) do
    with {:ok, session} <- sync_event(session, guild),
         {:ok, session} <- sync_message(session, guild),
         :ok <- announce(session, guild) do
      update!(session, guild, :mark_synced, %{version: session.sync_version})
      :ok
    else
      {:error, %Error{retry_after: seconds}} when is_integer(seconds) -> {:snooze, seconds}
      {:error, error} -> {:error, error}
    end
  end

  ## The event

  defp sync_event(%{status: :scheduled, discord_event_id: nil} = session, guild) do
    if begun?(session), do: {:ok, session}, else: create_event(session, guild)
  end

  defp sync_event(%{status: :scheduled} = session, guild) do
    cond do
      not Event.begun?(session) -> two_way(session, guild, :upcoming)
      begun?(session) -> two_way(session, guild, :begun)
      true -> replace_event(session, guild)
    end
  end

  # An event that's over can't be changed, so it's cancelled once and forgotten.
  defp sync_event(%{status: :cancelled, discord_event_id: id} = session, guild) when id != nil do
    status = if Event.begun?(session), do: @event_completed, else: @event_cancelled
    end_event(session, guild, status)
  end

  # Discord ends the event of a completed session by itself.
  defp sync_event(session, _guild), do: {:ok, session}

  defp create_event(session, guild) do
    case API.create_event(guild.discord_id, Payloads.event(session, guild)) do
      {:ok, %{"id" => id} = answer} ->
        session = record(session, guild, %{discord_event_id: String.to_integer(id)})
        {:ok, record_baseline(session, guild, EventFields.from_rest(answer))}

      {:error, error} ->
        refused(error, session, guild)
    end
  end

  ## Edits on both sides

  # The event is read first: what was changed on Discord alone is taken
  # (`EventMerge`), and then whatever still differs is sent. A begun event's
  # start is left alone either way, as Discord won't move it.
  defp two_way(session, guild, mode) do
    case API.get_event(guild.discord_id, session.discord_event_id) do
      {:ok, event} ->
        discord = EventFields.from_rest(event)
        session = pull(session, guild, discord, mode)
        push(session, guild, discord, mode)

      {:error, error} ->
        event_failed(error, session, guild, mode)
    end
  end

  defp pull(session, guild, discord, mode) do
    %{pull: pulled} =
      EventMerge.merge(
        baseline(session, discord, mode),
        EventFields.baseline(discord),
        desired(session, guild, discord, mode)
      )

    case Payloads.read_back(pulled, session, guild) do
      params when params == %{} -> session
      params -> apply_pulled(session, guild, params)
    end
  end

  defp apply_pulled(session, guild, params) do
    params =
      case Map.pop(params, :location) do
        {nil, params} ->
          params

        {location, params} ->
          Map.put(params, :venue_id, VenueMatch.find_or_create(guild, location).id)
      end

    # Times are what's refused (while the day is voted on, an end before the
    # start): the rest is taken without them.
    [params, Map.drop(params, [:starts_at, :ends_at])]
    |> Enum.uniq()
    |> Enum.reject(&(&1 == %{}))
    |> take_pulled(session, guild)
  end

  # Ours is sent back for whatever wasn't taken.
  defp take_pulled([], session, _guild), do: session

  defp take_pulled([params | fallbacks], session, guild) do
    session
    |> Ash.Changeset.for_update(:pull_from_discord, params, tenant: guild, authorize?: false)
    |> Ash.update()
    |> case do
      {:ok, _} ->
        {:ok, session} = load(session.id, guild)
        session

      {:error, error} ->
        Logger.warning(
          "Didn't take an edit made on Discord to session #{session.id} of guild " <>
            "#{guild.id}: " <> Exception.message(error)
        )

        take_pulled(fallbacks, session, guild)
    end
  end

  defp push(session, guild, discord, mode) do
    desired = desired(session, guild, discord, mode)
    changes = changes(desired, EventFields.baseline(discord), mode)

    changes =
      if discord.entity_type == @external or mode == :begun,
        do: changes,
        else: Map.merge(changes, in_person(desired))

    if changes == %{} do
      {:ok, record_baseline(session, guild, discord)}
    else
      case API.update_event(guild.discord_id, session.discord_event_id, changes) do
        {:ok, answer} ->
          {:ok, record_baseline(session, guild, sent(discord, changes, answer))}

        {:error, error} ->
          event_failed(error, session, guild, mode)
      end
    end
  end

  # What Discord has now as far as we know: what we read, with what we sent
  # as it answered. The rest of its answer may hold an edit made on Discord
  # since we read it, which is for the next run to take.
  defp sent(discord, changes, answer) do
    answer = EventFields.from_rest(answer)

    fields =
      for {key, field} <- [
            name: :name,
            description: :description,
            entity_metadata: :location,
            scheduled_start_time: :starts_at,
            scheduled_end_time: :ends_at
          ],
          Map.has_key?(changes, key),
          do: field

    Map.merge(discord, Map.take(answer, fields))
  end

  # What the event should be. A begun event keeps the start it has.
  defp desired(session, guild, discord, :begun),
    do: %{Payloads.event_fields(session, guild) | starts_at: discord.starts_at}

  defp desired(session, guild, _discord, :upcoming), do: Payloads.event_fields(session, guild)

  defp baseline(session, discord, mode) do
    case {EventFields.session_baseline(session), mode} do
      {nil, _mode} -> nil
      {baseline, :begun} -> %{baseline | starts_at: discord.starts_at}
      {baseline, :upcoming} -> baseline
    end
  end

  defp changes(desired, discord, mode) do
    times? = {desired.starts_at, desired.ends_at} != {discord.starts_at, discord.ends_at}

    [
      desired.name != discord.name && %{name: desired.name},
      desired.description != discord.description && %{description: desired.description},
      desired.location != discord.location &&
        %{entity_metadata: %{location: desired.location}},
      (times? and mode == :upcoming) &&
        %{scheduled_start_time: DateTime.to_iso8601(desired.starts_at)},
      times? && %{scheduled_end_time: DateTime.to_iso8601(desired.ends_at)}
    ]
    |> Enum.filter(& &1)
    |> Enum.reduce(%{}, &Map.merge(&2, &1))
  end

  # Turned into a voice or stage event on Discord: sessions are in person.
  defp in_person(desired) do
    %{
      entity_type: @external,
      channel_id: nil,
      entity_metadata: %{location: desired.location},
      scheduled_end_time: DateTime.to_iso8601(desired.ends_at)
    }
  end

  defp event_failed(error, session, guild, :upcoming) do
    if Event.gone?(error) do
      # Deleted on Discord, which cancels the session.
      Event.cancel_session(session, guild)
      load(session.id, guild)
    else
      refused(error, session, guild)
    end
  end

  defp event_failed(error, session, guild, :begun), do: forget_if_gone(error, session, guild)

  # Postponed after its event had begun.
  defp replace_event(session, guild) do
    case end_event(session, guild, @event_completed) do
      {:ok, %{discord_event_id: nil} = session} -> create_event(session, guild)
      other -> other
    end
  end

  defp end_event(session, guild, status) do
    case API.update_event(guild.discord_id, session.discord_event_id, %{status: status}) do
      {:ok, _} -> {:ok, Event.forget(session, guild)}
      {:error, error} -> forget_if_gone(error, session, guild)
    end
  end

  defp forget_if_gone(error, session, guild) do
    if Event.gone?(error),
      do: {:ok, Event.forget(session, guild)},
      else: refused(error, session, guild)
  end

  defp over?(session), do: DateTime.compare(session.ends_at, DateTime.utc_now()) != :gt

  defp begun?(session), do: DateTime.compare(session.starts_at, DateTime.utc_now()) != :gt

  ## The message

  defp sync_message(session, guild) do
    MessageSync.sync(session, guild, Payloads.message(session, guild),
      label: "session",
      post?: session.status == :scheduled
    )
  end

  ## Late changes

  # Told, or nothing to tell: either way people are up to date now.
  defp announce(%{late_announcement_pending?: false} = session, guild),
    do: mark_announced(session, guild)

  defp announce(session, guild) do
    messages =
      Announcement.messages(session, announced_venue(session, guild), people(session, guild))

    if messages == [] or over?(session),
      do: mark_announced(session, guild),
      else: session |> places(guild) |> tell(messages, session, guild)
  end

  # Where to tell people, in order of preference: the thread on the message,
  # the channel it's in, and the booking channel if that's another one by now.
  defp places(%{discord_message_id: nil}, guild), do: [{:channel, guild.booking_channel_id}]

  defp places(session, guild) do
    [
      :thread
      | Enum.uniq([session.discord_channel_id, guild.booking_channel_id])
        |> Enum.map(&{:channel, &1})
    ]
  end

  # Refused everywhere: it stays pending for the next change or setup.
  defp tell([], _messages, _session, _guild), do: :ok

  defp tell([place | others], messages, session, guild) do
    case post(place, messages, session) do
      :ok ->
        mark_announced(session, guild)

      {:error, error} ->
        with {:ok, _} <- refused(error, session, guild),
             do: tell(others, messages, session, guild)
    end
  end

  defp post(:thread, messages, session) do
    with :ok <- start_thread(session),
         do: post_all(messages, session.discord_message_id, session)
  end

  # As a reply to the session message, where that's in the same channel.
  defp post(
         {:channel, id},
         messages,
         %{discord_channel_id: id, discord_message_id: message_id} = session
       )
       when message_id != nil do
    reference = %{message_id: to_string(message_id), fail_if_not_exists: false}
    messages |> Enum.map(&Map.put(&1, :message_reference, reference)) |> post_all(id, session)
  end

  defp post({:channel, id}, messages, session), do: post_all(messages, id, session)

  # A message has one thread, with the message's ID.
  defp start_thread(session) do
    name = Payloads.truncate(session.title, 100)

    case API.start_thread(session.discord_channel_id, session.discord_message_id, name) do
      {:ok, _} -> :ok
      {:error, %Error{code: @thread_exists}} -> :ok
      {:error, error} -> {:error, error}
    end
  end

  defp post_all(messages, channel_id, session) do
    Enum.reduce_while(messages, :ok, fn message, :ok ->
      message =
        Map.merge(message, %{nonce: MessageSync.nonce(session, message), enforce_nonce: true})

      case API.create_message(channel_id, message) do
        {:ok, _} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  # Everyone going and interested, and the host (if any) if it's news to them.
  defp people(session, guild) do
    session =
      Ash.load!(session, [:host, participants: :user, interests: :user],
        tenant: guild,
        authorize?: false
      )

    host =
      if session.late_announcement_to_host? and session.host != nil,
        do: [session.host],
        else: []

    (session.participants ++ session.interests)
    |> Enum.map(& &1.user)
    |> Enum.concat(host)
    |> Enum.map(& &1.discord_id)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # `nil` if it has been merged into another since.
  defp announced_venue(session, guild) do
    case Ash.get(Venue, session.announced_venue_id, tenant: guild, authorize?: false) do
      {:ok, venue} -> venue
      {:error, _} -> nil
    end
  end

  defp mark_announced(session, guild) do
    told = %{
      starts_at: session.starts_at,
      ends_at: session.ends_at,
      venue_id: session.venue_id,
      status: session.status
    }

    if session.late_announcement_pending? or told != announced(session) do
      update!(session, guild, :mark_announced, Map.put(told, :version, session.sync_version))
    end

    :ok
  end

  defp announced(session) do
    %{
      starts_at: session.announced_starts_at,
      ends_at: session.announced_ends_at,
      venue_id: session.announced_venue_id,
      status: session.announced_status
    }
  end

  ## Results

  defp refused(error, session, guild), do: MessageSync.refused(error, session, guild, "session")

  defp record(session, guild, ids), do: update!(session, guild, :record_discord_ids, ids)

  # What Discord answered is what it has now. The start falls back to the
  # session's, which is what was sent, should an answer leave it out.
  defp record_baseline(session, guild, fields) do
    baseline = EventFields.baseline(fields)

    update!(session, guild, :record_event_baseline, %{
      discord_event_name: baseline.name,
      discord_event_description: baseline.description,
      discord_event_location: baseline.location,
      discord_event_starts_at: baseline.starts_at || session.starts_at,
      discord_event_ends_at: baseline.ends_at
    })
  end

  defp update!(%Session{} = session, guild, action, params),
    do: MessageSync.update!(session, guild, action, params)
end
