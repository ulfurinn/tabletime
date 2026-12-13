defmodule TableTime.Discord.EventWatchTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.EventWatch
  alias TableTime.Scheduling

  setup do
    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    host = member_fixture(guild)
    session = session_fixture(guild, host)

    session =
      Ash.Seed.update!(session, %{
        discord_event_id: 500,
        discord_event_name: "Game night",
        discord_event_description: "Bring snacks",
        discord_event_location: "Game café",
        discord_event_starts_at: session.starts_at,
        discord_event_ends_at: session.ends_at,
        discord_synced_version: session.sync_version
      })

    %{guild: guild, session: session}
  end

  defp as_discord_has_it(session, changes \\ %{}) do
    Map.merge(
      %{
        "id" => 500,
        "name" => "Game night",
        "description" => "Bring snacks",
        "scheduled_start_time" => DateTime.to_iso8601(session.starts_at),
        "scheduled_end_time" => DateTime.to_iso8601(session.ends_at),
        "status" => 1,
        "entity_type" => 3,
        "entity_metadata" => %{"location" => "Game café"}
      },
      changes
    )
  end

  defp sync_version(ctx),
    do: Scheduling.get_session!(ctx.session.id, tenant: ctx.guild, authorize?: false).sync_version

  test "an edit made on Discord asks for a sync", ctx do
    EventWatch.changed(
      ctx.guild.discord_id,
      as_discord_has_it(ctx.session, %{"name" => "Friday"})
    )

    assert sync_version(ctx) == ctx.session.sync_version + 1
  end

  test "our own edit coming back changes nothing", ctx do
    EventWatch.changed(ctx.guild.discord_id, as_discord_has_it(ctx.session))
    assert sync_version(ctx) == ctx.session.sync_version
  end

  test "times are compared to the minute", ctx do
    seconds_later = DateTime.to_iso8601(DateTime.add(ctx.session.starts_at, 30))

    EventWatch.changed(
      ctx.guild.discord_id,
      as_discord_has_it(ctx.session, %{"scheduled_start_time" => seconds_later})
    )

    assert sync_version(ctx) == ctx.session.sync_version
  end

  test "an event of an unknown server is ignored", ctx do
    assert :ok = EventWatch.changed(1, as_discord_has_it(ctx.session, %{"name" => "Friday"}))
    assert sync_version(ctx) == ctx.session.sync_version
  end
end
