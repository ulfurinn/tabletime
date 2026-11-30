defmodule TableTime.Scheduling.NotificationTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias Ash.Notifier.Notification
  alias TableTime.Scheduling

  setup do
    guild = guild_fixture(%{late_change_window_hours: 24})
    host = member_fixture(guild)
    Phoenix.PubSub.subscribe(TableTime.PubSub, Scheduling.topic(guild, :sessions))
    %{guild: guild, host: host}
  end

  test "session changes are broadcast on the guild's topic", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    assert_receive %Notification{action: %{name: :create}, data: %{id: id}}
    assert id == session.id

    Scheduling.cancel_session!(session, actor: ctx.host, tenant: ctx.guild)
    assert_receive %Notification{action: %{name: :cancel}, data: %{status: :cancelled}}
  end

  test "the notification carries the late-change flag", ctx do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    session =
      session_fixture(ctx.guild, ctx.host, %{
        starts_at_local: NaiveDateTime.add(now, 3600),
        ends_at_local: NaiveDateTime.add(now, 4 * 3600)
      })

    Scheduling.cancel_session!(session, actor: ctx.host, tenant: ctx.guild)
    assert_receive %Notification{action: %{name: :cancel}, data: %{late_change?: true}}
  end

  test "joining broadcasts the participant and the session's sync request", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    member = member_fixture(ctx.guild)

    Scheduling.join_session!(session.id, actor: member, tenant: ctx.guild)

    assert_receive %Notification{action: %{name: :join}}
    assert_receive %Notification{action: %{name: :request_sync}}
  end

  test "other guilds' changes don't arrive", ctx do
    other = guild_fixture()
    session_fixture(other, member_fixture(other))

    refute_receive %Notification{}, 50
    _ = ctx
  end
end
