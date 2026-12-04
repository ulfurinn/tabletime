defmodule TableTime.Discord.NudgeTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session
  alias TableTime.TimeTravel

  setup do
    stub_rest(fn
      :post, ["channels", _, "messages"], _ -> {200, %{"id" => "900"}}
      _, _, _ -> {200, %{"id" => "500"}}
    end)

    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    owner = member_fixture(guild)
    series = series_fixture(guild, owner)

    [night | _] =
      Session
      |> Ash.Query.filter(series_id == ^series.id)
      |> Ash.Query.sort(starts_at: :asc)
      |> Ash.read!(tenant: guild, authorize?: false)

    %{guild: guild, owner: owner, series: series, night: night}
  end

  defp starting_in(night, days) do
    starts_at = DateTime.utc_now() |> DateTime.add(days, :day) |> DateTime.truncate(:second)

    TimeTravel.set(night,
      starts_at: starts_at,
      ends_at: DateTime.add(starts_at, 4, :hour),
      inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)
    )
  end

  defp nudge, do: AshOban.Test.schedule_and_run_triggers({Session, :nudge})

  defp nudges(channel \\ "700") do
    receive do
      {:discord, :post, ["channels", ^channel, "messages"], %{"content" => content} = message} ->
        if content =~ "host", do: [message | nudges(channel)], else: nudges(channel)

      {:discord, _, _, _} ->
        nudges(channel)
    after
      0 -> []
    end
  end

  test "an empty night without a host gets one nudge", ctx do
    starting_in(ctx.night, 2)

    nudge()
    nudge()

    assert [message] = nudges()
    assert message["content"] =~ "Nobody is hosting"
    assert message["content"] =~ "nobody has joined"
    assert message["allowed_mentions"] == %{"parse" => []}

    ids = for row <- message["components"], button <- row["components"], do: button["custom_id"]
    assert "host:#{ctx.night.id}" in ids

    assert Ash.reload!(ctx.night, tenant: ctx.guild, authorize?: false).nudged_at != nil
  end

  test "the nudge says how many are going", ctx do
    starting_in(ctx.night, 2)
    Scheduling.join_session!(ctx.night.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)

    nudge()

    assert [message] = nudges()
    assert message["content"] =~ "1 going"
  end

  test "a night with a host isn't nudged", ctx do
    starting_in(ctx.night, 2)
    Scheduling.claim_host!(ctx.night, actor: ctx.owner, tenant: ctx.guild)

    nudge()
    assert nudges() == []
  end

  test "a night booked less than a day ago isn't nudged", ctx do
    starting_in(ctx.night, 2)
    TimeTravel.set(ctx.night, inserted_at: DateTime.utc_now())

    nudge()
    assert nudges() == []
  end

  test "a night further off than the server's setting isn't nudged yet", ctx do
    starting_in(ctx.night, 5)

    nudge()
    assert nudges() == []
  end

  test "a paused series' nights aren't nudged", ctx do
    Scheduling.join_session!(ctx.night.id, actor: member_fixture(ctx.guild), tenant: ctx.guild)
    starting_in(ctx.night, 2)
    Scheduling.pause_series!(ctx.series, actor: ctx.owner, tenant: ctx.guild)

    nudge()
    assert nudges() == []
  end
end
