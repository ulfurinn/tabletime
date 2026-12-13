defmodule TableTime.Discord.AdoptionTest do
  use TableTime.DataCase, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub
  import TableTime.Fixtures

  alias TableTime.Discord.Adoption
  alias TableTime.Discord.PromptSync
  alias TableTime.Discord.SessionSync
  alias TableTime.Repo
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.Session

  import Ecto.Query, only: [from: 2]

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    venue = venue_fixture(guild, %{name: "Café Meeple"})
    presser = member_fixture(guild)

    discord =
      start_supervised!({Agent, fn -> %{event: event(), refuse?: false, creator?: true} end})

    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", "900"], _ ->
        case Agent.get(discord, & &1.event) do
          nil -> {404, %{"code" => 10_070}}
          event -> {200, event}
        end

      :patch, ["guilds", _, "scheduled-events", "900"], body ->
        if Agent.get(discord, & &1.refuse?),
          do: {403, %{"code" => 50_013, "message" => "Missing Permissions"}},
          else: {200, Map.merge(Agent.get(discord, & &1.event), body)}

      :get, ["guilds", _, "members", "42"], _ ->
        if Agent.get(discord, & &1.creator?),
          do:
            {200,
             %{"user" => %{"id" => "42", "username" => "anna"}, "nick" => "Anna", "roles" => []}},
          else: {404, %{"code" => 10_007}}

      :post, ["channels", _, "messages"], _ ->
        {200, %{"id" => "601"}}

      :patch, ["channels" | _], _ ->
        {200, %{}}

      :delete, ["channels" | _], _ ->
        {204, nil}
    end)

    prompt =
      Ash.Seed.seed!(EventPrompt, %{
        guild_id: guild.id,
        discord_event_id: 900,
        creator_discord_id: 42,
        name: "Friday games",
        status: :adopting,
        pressed_by_id: presser.id,
        discord_message_id: 800,
        discord_channel_id: 700,
        sync_version: 3,
        discord_synced_version: 3
      })

    %{guild: guild, venue: venue, presser: presser, discord: discord, prompt: prompt}
  end

  defp event do
    starts_at = DateTime.utc_now() |> DateTime.add(2, :day) |> DateTime.truncate(:second)

    %{
      "id" => "900",
      "name" => "Friday games",
      "description" => "Bring snacks",
      "entity_type" => 3,
      "status" => 1,
      "entity_metadata" => %{"location" => "café meeple"},
      "scheduled_start_time" => DateTime.to_iso8601(starts_at),
      "scheduled_end_time" => DateTime.to_iso8601(DateTime.add(starts_at, 4, :hour)),
      "creator_id" => "42",
      "creator" => %{"id" => "42", "bot" => false}
    }
  end

  defp discord(ctx, changes), do: Agent.update(ctx.discord, &Map.merge(&1, changes))

  defp run(ctx), do: Adoption.run(ctx.prompt.id, ctx.guild.id)

  defp prompt(ctx), do: Ash.get!(EventPrompt, ctx.prompt.id, tenant: ctx.guild, authorize?: false)

  defp sessions(ctx),
    do:
      Ash.read!(Session,
        tenant: ctx.guild,
        authorize?: false,
        load: [:host, :venue, :participants]
      )

  test "the event becomes a session that takes over the prompt's message", ctx do
    assert :ok = run(ctx)

    assert [session] = sessions(ctx)
    assert session.title == "Friday games"
    assert session.description == "Bring snacks"
    assert session.venue_id == ctx.venue.id
    assert session.host.discord_id == 42
    assert session.participants == []
    assert session.discord_event_id == 900
    assert session.discord_message_id == 800
    assert session.discord_channel_id == 700
    assert DateTime.diff(session.ends_at, session.starts_at, :hour) == 4

    prompt = prompt(ctx)
    assert prompt.status == :adopted
    assert prompt.session_id == session.id
    assert prompt.discord_message_id == nil

    assert [_job] =
             Repo.all(from j in Oban.Job, where: like(j.worker, "%ReconcileInterest%"))

    assert :ok = SessionSync.run(session.id, ctx.guild.id)
    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], _}
    refute_received {:discord, :post, ["channels", _, "messages"], _}
  end

  test "without Manage Events the prompt says so, and can be pressed again", ctx do
    discord(ctx, %{refuse?: true})

    assert :ok = run(ctx)
    assert sessions(ctx) == []

    prompt = prompt(ctx)
    assert prompt.status == :open
    assert prompt.missing_permission?

    assert :ok = PromptSync.run(prompt.id, ctx.guild.id)
    assert_received {:discord, :patch, ["channels", "700", "messages", "800"], message}
    assert message["content"] =~ "Manage Events"
  end

  test "if the creator has left, whoever pressed hosts", ctx do
    discord(ctx, %{creator?: false})

    assert :ok = run(ctx)
    assert [session] = sessions(ctx)
    assert session.host_id == ctx.presser.id
  end

  test "an unknown location becomes a venue", ctx do
    discord(ctx, %{event: Map.put(event(), "entity_metadata", %{"location" => "Anna's place"})})

    assert :ok = run(ctx)
    assert [session] = sessions(ctx)
    assert session.venue.name == "Anna's place"
  end

  test "an event that's gone closes the prompt", ctx do
    discord(ctx, %{event: nil})

    assert :ok = run(ctx)
    assert sessions(ctx) == []
    assert prompt(ctx).status == :closed
  end

  test "an event that can no longer be a session goes back to waiting", ctx do
    discord(ctx, %{event: Map.merge(event(), %{"entity_type" => 2, "entity_metadata" => nil})})

    assert :ok = run(ctx)
    assert sessions(ctx) == []
    assert prompt(ctx).status == :waiting
  end

  test "running twice makes one session", ctx do
    assert :ok = run(ctx)
    assert :ok = run(ctx)
    assert [_] = sessions(ctx)
  end

  test "a retry after the session was made only finishes the prompt", ctx do
    session = session_fixture(ctx.guild, ctx.presser)
    Ash.Seed.update!(session, %{discord_event_id: 900})

    assert :ok = run(ctx)
    assert [_] = sessions(ctx)

    prompt = prompt(ctx)
    assert prompt.status == :adopted
    assert prompt.session_id == session.id
  end

  test "a job that keeps failing puts the prompt back", ctx do
    capture_log(fn ->
      prompt(ctx)
      |> Ash.Changeset.for_update(:adoption_failed, %{error: "boom"},
        tenant: ctx.guild,
        authorize?: false
      )
      |> Ash.update!()
    end)

    assert prompt(ctx).status == :open
  end
end
