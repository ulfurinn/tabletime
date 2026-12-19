defmodule TableTime.Discord.CatchUp do
  @moduledoc """
  Catches up on a server's events when the bot comes back or the server is
  set up: events edited while the bot was away get their sessions synced,
  prompts are refreshed or closed, and events made by hand that nobody has
  been asked about are asked about.

  Many at once (more than #{3}) go into one list
  (`TableTime.Scheduling.PromptList`) rather than a message each; once a list
  is open, later ones join it. A few become single prompts, as if just created.
  """

  require Ash.Query

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.EventFields
  alias TableTime.Discord.EventWatch
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.Session

  @singles_max 3

  @spec run(String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, events} <- API.list_events(guild.discord_id) do
      catch_up(guild, Enum.map(events, &EventFields.from_rest/1))
    else
      {:error, %Error{retry_after: seconds}} when is_integer(seconds) -> {:snooze, seconds}
      {:error, %Error{kind: :retry} = error} -> {:error, error}
      # Refused: the next catch-up tries again.
      _ -> :ok
    end
  end

  defp catch_up(guild, events) do
    ids = Enum.map(events, & &1.id)
    sessions = Map.new(read(Session, guild, ids), &{&1.discord_event_id, &1})

    prompts =
      [tenant: guild, authorize?: false]
      |> Scheduling.list_event_prompts!()
      |> Map.new(&{&1.discord_event_id, &1})

    for event <- events,
        session = sessions[event.id],
        session.status == :scheduled,
        EventFields.session_baseline(session) != EventFields.baseline(event),
        do: Scheduling.request_session_sync!(session, tenant: guild, authorize?: false)

    for event <- events,
        prompt = prompts[event.id],
        not EventPrompt.final?(prompt),
        do: Scheduling.request_event_prompt_sync!(prompt, tenant: guild, authorize?: false)

    for {event_id, prompt} <- prompts,
        prompt.status in [:waiting, :open, :adopting],
        event_id not in ids,
        do: Scheduling.close_event_prompt!(prompt, tenant: guild, authorize?: false)

    now = DateTime.utc_now()

    events
    |> Enum.reject(&(Map.has_key?(sessions, &1.id) or Map.has_key?(prompts, &1.id)))
    |> Enum.filter(&EventPrompt.eligible?(&1, now))
    |> ask(guild)

    :ok
  end

  defp ask([], _guild), do: :ok

  defp ask(events, guild) do
    case Scheduling.get_open_prompt_list!(tenant: guild, authorize?: false) do
      nil when length(events) <= @singles_max ->
        Enum.each(events, &EventWatch.changed(guild.discord_id, %{"id" => &1.id}))

      nil ->
        [tenant: guild, authorize?: false]
        |> Scheduling.create_prompt_list!()
        |> add(events, guild)

      list ->
        add(list, events, guild)
    end
  end

  defp add(list, events, guild) do
    for event <- events do
      Scheduling.record_listed_event!(
        %{
          discord_event_id: event.id,
          list_id: list.id,
          creator_discord_id: event.creator_id,
          name: event.name,
          location: event.location,
          starts_at: event.starts_at,
          ends_at: event.ends_at
        },
        tenant: guild,
        authorize?: false
      )
    end

    Scheduling.request_prompt_list_sync!(list, tenant: guild, authorize?: false)
  end

  defp read(Session, guild, ids) do
    Session
    |> Ash.Query.filter(discord_event_id in ^ids)
    |> Ash.read!(tenant: guild, authorize?: false)
  end
end
