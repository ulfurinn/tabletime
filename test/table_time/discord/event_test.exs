defmodule TableTime.Discord.EventTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.Event
  alias TableTime.Scheduling

  setup do
    guild = set_up_guild_fixture()
    host = member_fixture(guild)
    session = session_fixture(guild, host)
    %{guild: guild, host: host, session: with_event(session, session.starts_at)}
  end

  defp with_event(session, starts_at),
    do: Ash.Seed.update!(session, %{discord_event_id: 500, discord_event_starts_at: starts_at})

  defp reload(ctx), do: Ash.reload!(ctx.session, tenant: ctx.guild, authorize?: false)

  test "removing a session's event cancels the session", ctx do
    Phoenix.PubSub.subscribe(TableTime.PubSub, Scheduling.topic(ctx.guild, :sessions))

    assert :ok = Event.removed(ctx.guild.discord_id, 500)

    assert %{status: :cancelled, discord_event_id: nil} = reload(ctx)
    # Open web pages hear of it.
    assert_receive %Ash.Notifier.Notification{action: %{name: :cancel}}
  end

  test "a late one is to be announced", ctx do
    soon = DateTime.utc_now() |> DateTime.add(6, :hour) |> DateTime.truncate(:second)
    ctx.session |> Ash.Seed.update!(%{starts_at: soon}) |> with_event(soon)

    Event.removed(ctx.guild.discord_id, 500)
    assert reload(ctx).late_announcement_pending?
  end

  test "events that aren't ours are ignored", ctx do
    other = set_up_guild_fixture()

    assert :ok = Event.removed(ctx.guild.discord_id, 999)
    assert :ok = Event.removed(1, 500)
    assert :ok = Event.removed(other.discord_id, 500)
    assert reload(ctx).status == :scheduled
  end

  test "the removal of a session cancelled here changes nothing", ctx do
    cancelled = Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
    assert :ok = Event.removed(ctx.guild.discord_id, 500)
    assert reload(ctx).sync_version == cancelled.sync_version
  end

  test "an event that had begun just ends", ctx do
    with_event(ctx.session, DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second))
    assert :ok = Event.removed(ctx.guild.discord_id, 500)
    assert reload(ctx).status == :scheduled
  end

  test "twice is once", ctx do
    Event.removed(ctx.guild.discord_id, 500)
    version = reload(ctx).sync_version
    assert :ok = Event.removed(ctx.guild.discord_id, 500)
    assert reload(ctx).sync_version == version
  end
end
