defmodule TableTime.Discord.PromptSyncTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Discord.Event
  alias TableTime.Discord.EventWatch
  alias TableTime.Discord.PromptSync
  alias TableTime.Scheduling.EventPrompt

  # A Discord with the events in an Agent, by ID; messages are numbered 800.
  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    events = start_supervised!({Agent, fn -> %{} end})

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", id], _ ->
        case Agent.get(events, &Map.get(&1, id)) do
          nil -> {404, %{"code" => 10_070}}
          event -> {200, event}
        end

      :post, ["channels", _, "messages"], _ ->
        {200, %{"id" => "800"}}

      :patch, ["channels" | _], _ ->
        {200, %{}}

      :delete, ["channels" | _], _ ->
        {204, nil}
    end)

    %{guild: guild, events: events}
  end

  defp event(id, changes) do
    starts_at = DateTime.utc_now() |> DateTime.add(2, :day) |> DateTime.truncate(:second)

    Map.merge(
      %{
        "id" => to_string(id),
        "name" => "Friday games",
        "description" => "",
        "entity_type" => 3,
        "status" => 1,
        "entity_metadata" => %{"location" => "Café"},
        "scheduled_start_time" => DateTime.to_iso8601(starts_at),
        "scheduled_end_time" => DateTime.to_iso8601(DateTime.add(starts_at, 4, :hour)),
        "creator_id" => "42",
        "creator" => %{"id" => "42", "bot" => false}
      },
      changes
    )
  end

  # The event exists on Discord, and the bot hears of it.
  defp created(ctx, id, changes \\ %{}) do
    put_event(ctx, id, changes)
    EventWatch.changed(ctx.guild.discord_id, %{"id" => id})
    prompt(ctx, id)
  end

  defp put_event(ctx, id, changes),
    do: Agent.update(ctx.events, &Map.put(&1, to_string(id), event(id, changes)))

  defp prompt(ctx, id) do
    EventPrompt
    |> Ash.Query.filter(discord_event_id == ^id)
    |> Ash.read_one!(tenant: ctx.guild, authorize?: false)
  end

  defp run(ctx, prompt), do: PromptSync.run(prompt.id, ctx.guild.id)

  defp posted(ctx, id) do
    prompt = created(ctx, id)
    assert :ok = run(ctx, prompt)
    flush()
    prompt(ctx, id)
  end

  defp flush do
    receive do
      {:discord, _, _, _} -> flush()
      {:discord_authorization, _} -> flush()
    after
      0 -> :ok
    end
  end

  defp custom_ids(message) do
    for row <- message["components"], button <- row["components"], do: button["custom_id"]
  end

  test "an event made by hand is asked about, pinging only its creator", ctx do
    prompt = created(ctx, 900)
    assert :ok = run(ctx, prompt)

    assert_received {:discord, :post, ["channels", "700", "messages"], message}
    assert message["content"] =~ "<@42>"
    assert message["content"] =~ "Friday games"
    assert message["allowed_mentions"] == %{"users" => ["42"]}
    assert custom_ids(message) == ["prompt:manage:#{prompt.id}", "prompt:dismiss:#{prompt.id}"]

    prompt = prompt(ctx, 900)
    assert prompt.status == :open
    assert prompt.discord_message_id == 800
    assert prompt.creator_discord_id == 42
    assert prompt.name == "Friday games"
  end

  test "an event heard of again is asked about once, and its prompt brought up to date", ctx do
    prompt = posted(ctx, 900)
    put_event(ctx, 900, %{"name" => "Saturday games"})
    EventWatch.changed(ctx.guild.discord_id, %{"id" => 900})

    assert :ok = run(ctx, prompt)
    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "Saturday games"
    refute_received {:discord, :post, _, _}
  end

  test "events that can't be sessions aren't asked about", ctx do
    variants = [
      %{"entity_type" => 2, "entity_metadata" => nil},
      %{"recurrence_rule" => %{"frequency" => 2}},
      %{"creator" => %{"id" => "43", "bot" => true}},
      %{"creator" => nil, "creator_id" => nil},
      %{"scheduled_start_time" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -60))}
    ]

    for {changes, id} <- Enum.with_index(variants, 901) do
      prompt = created(ctx, id, changes)
      assert :ok = run(ctx, prompt)
      assert prompt(ctx, id).status == :waiting, inspect(changes)
    end

    refute_received {:discord, :post, _, _}
  end

  test "an event turned into one that can't be a session loses its prompt", ctx do
    prompt = posted(ctx, 900)
    put_event(ctx, 900, %{"entity_type" => 2, "entity_metadata" => nil})
    EventWatch.changed(ctx.guild.discord_id, %{"id" => 900})

    assert :ok = run(ctx, prompt)
    assert_received {:discord, :delete, ["channels", "700", "messages", "800"], _}

    prompt = prompt(ctx, 900)
    assert prompt.status == :waiting
    assert prompt.discord_message_id == nil
  end

  test "a deleted event's prompt is taken away", ctx do
    prompt = posted(ctx, 900)
    Event.removed(ctx.guild.discord_id, 900)
    assert prompt(ctx, 900).status == :closed

    assert :ok = run(ctx, prompt)
    assert_received {:discord, :delete, ["channels", "700", "messages", "800"], _}
  end

  test "an event found gone closes its prompt", ctx do
    prompt = posted(ctx, 900)
    Agent.update(ctx.events, &Map.delete(&1, "900"))
    EventWatch.changed(ctx.guild.discord_id, %{"id" => 900})

    assert :ok = run(ctx, prompt)
    assert prompt(ctx, 900).status == :closed
    assert_received {:discord, :delete, ["channels", "700", "messages", "800"], _}
  end

  test "a prompt is taken away once its event begins", ctx do
    prompt = posted(ctx, 900)
    Ash.Seed.update!(prompt, %{starts_at: DateTime.add(DateTime.utc_now(), -60)})

    AshOban.Test.schedule_and_run_triggers({EventPrompt, :close_begun})
    assert prompt(ctx, 900).status == :closed

    assert :ok = run(ctx, prompt)
    assert_received {:discord, :delete, ["channels", "700", "messages", "800"], _}
  end

  test "a dismissed event is left alone", ctx do
    prompt = posted(ctx, 900)
    prompt = Ash.Seed.update!(prompt, %{status: :dismissed, discord_message_id: nil})

    EventWatch.changed(ctx.guild.discord_id, %{"id" => 900})

    assert prompt(ctx, 900).sync_version == prompt.sync_version
    assert :ok = run(ctx, prompt)
    refute_received {:discord, _, _, _}
  end

  test "our own event, before its ID is kept, isn't asked about", ctx do
    prompt = created(ctx, 900, %{"creator" => %{"id" => "1", "bot" => true}})
    assert :ok = run(ctx, prompt)

    assert prompt(ctx, 900).status == :waiting
    refute_received {:discord, :post, _, _}
  end

  test "a session's event isn't asked about", ctx do
    session = session_fixture(ctx.guild, member_fixture(ctx.guild))
    Ash.Seed.update!(session, %{discord_event_id: 900})

    EventWatch.changed(ctx.guild.discord_id, %{"id" => 900})
    assert prompt(ctx, 900) == nil
  end
end
