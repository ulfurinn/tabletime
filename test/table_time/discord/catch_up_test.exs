defmodule TableTime.Discord.CatchUpTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import Ecto.Query, only: [from: 2]
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  require Ash.Query

  alias TableTime.Discord.Adoption
  alias TableTime.Discord.CatchUp
  alias TableTime.Discord.Event
  alias TableTime.Discord.Guilds
  alias TableTime.Repo
  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.PromptList
  alias TableTime.Scheduling.Session

  # A Discord with the events in an Agent, by ID. Messages get new IDs.
  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    events = start_supervised!({Agent, fn -> %{} end})

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events"], _ ->
        {200, events |> Agent.get(&Map.values/1) |> Enum.sort_by(& &1["id"])}

      :get, ["guilds", _, "scheduled-events", id], _ ->
        case Agent.get(events, &Map.get(&1, id)) do
          nil -> {404, %{"code" => 10_070}}
          event -> {200, event}
        end

      :patch, ["guilds", _, "scheduled-events", id], body ->
        {200, Map.merge(Agent.get(events, &Map.get(&1, id)), body)}

      :get, ["guilds", _, "members", id], _ ->
        {200, %{"user" => %{"id" => id, "username" => "u#{id}"}, "roles" => []}}

      :post, ["channels", _, "messages"], _ ->
        {200, %{"id" => to_string(System.unique_integer([:positive]))}}

      :post, ["interactions" | _], _ ->
        {204, nil}

      :patch, ["channels" | _], _ ->
        {200, %{}}

      :delete, ["channels" | _], _ ->
        {204, nil}
    end)

    %{guild: guild, events: events}
  end

  # Event `n` starts `n` hours after tomorrow, and was made by user `1000 + n`.
  defp put_events(ctx, ns), do: Enum.each(ns, &put_event(ctx, &1))

  defp put_event(ctx, n, changes \\ %{}) do
    starts_at =
      DateTime.utc_now()
      |> DateTime.add(1, :day)
      |> DateTime.add(n, :hour)
      |> DateTime.truncate(:second)

    event =
      Map.merge(
        %{
          "id" => to_string(900 + n),
          "name" => "Event #{n}",
          "description" => "",
          "entity_type" => 3,
          "status" => 1,
          "entity_metadata" => %{"location" => "Café"},
          "scheduled_start_time" => DateTime.to_iso8601(starts_at),
          "scheduled_end_time" => DateTime.to_iso8601(DateTime.add(starts_at, 3, :hour)),
          "creator_id" => to_string(1000 + n),
          "creator" => %{"id" => to_string(1000 + n), "bot" => false}
        },
        changes
      )

    Agent.update(ctx.events, &Map.put(&1, event["id"], event))
  end

  defp catch_up(ctx) do
    assert :ok = CatchUp.run(ctx.guild.id)
    sync()
  end

  defp sync do
    AshOban.Test.schedule_and_run_triggers({EventPrompt, :sync_discord})
    AshOban.Test.schedule_and_run_triggers({PromptList, :sync_discord})
  end

  defp posts do
    receive do
      {:discord, :post, ["channels", "700", "messages"], message} -> [message | posts()]
      {:discord, _, _, _} -> posts()
      {:discord_authorization, _} -> posts()
    after
      0 -> []
    end
  end

  defp list_edits do
    receive do
      {:discord, :patch, ["channels", "700", "messages", _], message} -> [message | list_edits()]
      {:discord, _, _, _} -> list_edits()
      {:discord_authorization, _} -> list_edits()
    after
      0 -> []
    end
  end

  defp drain do
    receive do
      {:discord, method, path, body} -> [{method, path, body} | drain()]
      {:discord_authorization, _} -> drain()
    after
      0 -> []
    end
  end

  defp manage_buttons(message) do
    for row <- message["components"],
        button <- row["components"],
        String.starts_with?(button["custom_id"], "prompt:manage:"),
        do: button["label"]
  end

  defp lines(message),
    do: message |> Map.fetch!("embeds") |> hd() |> Map.fetch!("description") |> String.split("\n")

  defp list(ctx), do: Ash.read_one!(PromptList, tenant: ctx.guild, authorize?: false)

  defp prompt(ctx, n) do
    EventPrompt
    |> Ash.Query.filter(discord_event_id == ^(900 + n))
    |> Ash.read_one!(tenant: ctx.guild, authorize?: false)
  end

  test "many events are asked about in one list, pinging each creator once", ctx do
    put_events(ctx, 1..5)
    catch_up(ctx)

    assert [message] = posts()
    assert manage_buttons(message) == Enum.map(1..5, &"Manage #{&1}")
    assert length(lines(message)) == 5

    for n <- 1..5, do: assert(message["content"] =~ "<@#{1000 + n}>")
    assert Enum.sort(message["allowed_mentions"]["users"]) == Enum.map(1001..1005, &to_string/1)
  end

  test "a few events are asked about one by one", ctx do
    put_events(ctx, 1..2)
    catch_up(ctx)

    messages = posts()
    assert length(messages) == 2
    assert Enum.all?(messages, &(&1["content"] =~ "shall I manage"))
    assert list(ctx) == nil
  end

  test "a later catch-up adds to the open list without pinging again", ctx do
    put_events(ctx, 1..5)
    catch_up(ctx)
    posts()

    put_event(ctx, 6)
    catch_up(ctx)

    assert [edit | _] = list_edits()
    assert length(lines(edit)) == 6
    assert edit["allowed_mentions"] == %{"parse" => []}
    assert posts() == []
  end

  test "a long list shows the soonest, and closing one brings the next in", ctx do
    put_events(ctx, 1..30)
    catch_up(ctx)

    assert [message] = posts()
    assert length(manage_buttons(message)) == 24
    refute Enum.any?(lines(message), &(&1 =~ "Event 25"))

    Agent.update(ctx.events, &Map.delete(&1, "901"))
    Event.removed(ctx.guild.discord_id, 901)
    sync()

    [edit | _] = list_edits()
    assert length(manage_buttons(edit)) == 24
    assert Enum.any?(lines(edit), &(&1 =~ "Event 25"))
    refute Enum.any?(lines(edit), &(&1 =~ "**Event 1**"))
  end

  test "taking over an event from the list gives it its own message, and links it", ctx do
    put_events(ctx, 1..5)
    catch_up(ctx)
    posts()

    creator = discord_member(%{discord_id: 1001})
    interact(component(ctx.guild, "prompt:manage:#{prompt(ctx, 1).id}", creator))
    assert :ok = Adoption.run(prompt(ctx, 1).id, ctx.guild.id)

    [session] = Ash.read!(Session, tenant: ctx.guild, authorize?: false)
    assert session.discord_message_id == nil

    # One drain runs every Discord job: the session's, the prompt's and the list's.
    AshOban.Test.schedule_and_run_triggers({Session, :sync_discord})
    sync()
    calls = drain()

    assert [_session_message] =
             for({:post, ["channels", "700", "messages"], message} <- calls, do: message)

    [edit | _] =
      for {:patch, ["channels", "700", "messages", _], message} <- Enum.reverse(calls),
          do: message

    assert length(manage_buttons(edit)) == 4
    assert Enum.any?(lines(edit), &(&1 =~ "/sessions/#{session.id}"))
  end

  test "a moderator may say none of them are game sessions, which ends the list", ctx do
    put_events(ctx, 1..5)
    catch_up(ctx)
    posts()

    custom_id = "prompt:dismiss_list:#{list(ctx).id}"

    refused = interact(component(ctx.guild, custom_id, discord_member(%{discord_id: 1001})))
    assert text(refused) == "You're not allowed to do that."
    assert prompt(ctx, 1).status == :open

    answer = interact(component(ctx.guild, custom_id, discord_member(%{permissions: 1 <<< 33})))
    assert text(answer) == "OK, I'll leave them alone."
    assert prompt(ctx, 1).status == :dismissed

    sync()
    assert_received {:discord, :delete, ["channels", "700", "messages", _], _}
    assert list(ctx).status == :done
  end

  test "a session's event edited while the bot was away is synced", ctx do
    session = session_fixture(ctx.guild, member_fixture(ctx.guild))

    session =
      Ash.Seed.update!(session, %{
        discord_event_id: 950,
        discord_event_name: "Game night",
        discord_synced_version: session.sync_version
      })

    put_event(ctx, 50, %{"name" => "Renamed", "creator" => %{"id" => "1", "bot" => true}})
    assert :ok = CatchUp.run(ctx.guild.id)

    session = Scheduling.get_session!(session.id, tenant: ctx.guild, authorize?: false)
    assert session.sync_version > session.discord_synced_version
    assert prompt(ctx, 50) == nil
  end

  test "an open prompt whose event is gone is closed", ctx do
    put_events(ctx, 1..2)
    catch_up(ctx)

    Agent.update(ctx.events, &Map.delete(&1, "901"))
    assert :ok = CatchUp.run(ctx.guild.id)
    assert prompt(ctx, 1).status == :closed
  end

  test "the bot coming back asks for one catch-up" do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})

    Guilds.available(%{id: guild.discord_id, name: guild.name})
    Guilds.available(%{id: guild.discord_id, name: guild.name})

    jobs = Repo.all(from j in Oban.Job, where: like(j.worker, "%CatchUpEvents%"))
    assert [_] = Enum.filter(jobs, &(&1.args["primary_key"]["id"] == guild.id))
  end

  test "a list left with only sessions that have begun goes away", ctx do
    put_events(ctx, 1..4)
    catch_up(ctx)
    drain()

    session = session_fixture(ctx.guild, member_fixture(ctx.guild))
    began = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
    Ash.Seed.update!(session, %{starts_at: began})

    for n <- 1..4,
        do: Ash.Seed.update!(prompt(ctx, n), %{status: :adopted, session_id: session.id})

    AshOban.Test.schedule_and_run_triggers({PromptList, :expire})
    AshOban.Test.schedule_and_run_triggers({PromptList, :sync_discord})

    assert_received {:discord, :delete, ["channels", "700", "messages", _], _}
    assert list(ctx).status == :done
  end

  test "setting a server up asks for a catch-up" do
    guild = guild_fixture()

    Scheduling.setup_guild!(guild, %{booking_channel_id: 700, default_timezone: "Etc/UTC"},
      authorize?: false
    )

    jobs = Repo.all(from j in Oban.Job, where: like(j.worker, "%CatchUpEvents%"))
    assert [_] = Enum.filter(jobs, &(&1.args["primary_key"]["id"] == guild.id))
  end
end
