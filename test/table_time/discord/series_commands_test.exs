defmodule TableTime.Discord.SeriesCommandsTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Scheduling

  setup do
    stub_rest(fn _, _, _ -> {200, %{"id" => "500"}} end)
    guild = set_up_guild_fixture()
    owner = member_fixture(guild)
    series = series_fixture(guild, owner, %{title: "Board games"})
    %{guild: guild, owner: owner, series: series, member: member_of(owner)}
  end

  defp run(ctx, name, member \\ nil) do
    options = %{"series" => ctx.series.id}
    interact(command(ctx.guild, ["tabletime", "series", name], options, member || ctx.member))
  end

  defp press(ctx, response, label),
    do: interact(component(ctx.guild, buttons(response)[label], ctx.member))

  defp status(ctx), do: Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false).status

  test "list shows the series with their rule and next night", ctx do
    paused = series_fixture(ctx.guild, ctx.owner, %{title: "Quiet one"})
    Scheduling.pause_series!(paused, tenant: ctx.guild, authorize?: false)
    ended = series_fixture(ctx.guild, ctx.owner, %{title: "Gone"})
    Scheduling.end_series!(ended, tenant: ctx.guild, authorize?: false)

    list =
      text(interact(command(ctx.guild, ["tabletime", "series", "list"], %{}, ctx.member)))

    assert list =~ "Board games"
    assert list =~ "Every "
    assert list =~ "(<#{TableTimeWeb.Endpoint.url()}/g/#{ctx.guild.id}/series/#{ctx.series.id}>)"
    assert list =~ ~r/next <t:\d+:F>/
    assert list =~ "Quiet one"
    assert list =~ "paused"
    refute list =~ "Gone"
  end

  test "list says when there are none", ctx do
    Scheduling.end_series!(ctx.series, tenant: ctx.guild, authorize?: false)

    list =
      text(interact(command(ctx.guild, ["tabletime", "series", "list"], %{}, ctx.member)))

    assert list =~ "No series"
  end

  test "pause and resume", ctx do
    assert text(run(ctx, "pause")) =~ "Paused"
    assert status(ctx) == :paused

    assert text(run(ctx, "pause")) =~ "isn't running"

    assert text(run(ctx, "resume")) =~ "Resumed"
    assert status(ctx) == :active
  end

  test "only the owner and moderators may", ctx do
    assert text(run(ctx, "pause", discord_member())) == "You're not allowed to do that."
    assert status(ctx) == :active

    run(ctx, "pause", discord_member(%{permissions: 1 <<< 33}))
    assert status(ctx) == :paused
  end

  test "end asks first", ctx do
    response = run(ctx, "end")
    assert text(response) =~ "Board games"
    assert status(ctx) == :active

    press(ctx, response, "Keep it")
    assert status(ctx) == :active

    response = run(ctx, "end")
    assert text(press(ctx, response, "Yes, end it")) =~ "Ended"
    assert status(ctx) == :ended
  end

  test "an unknown series says so", ctx do
    options = %{"series" => Ecto.UUID.generate()}
    response = interact(command(ctx.guild, ["tabletime", "series", "pause"], options, ctx.member))
    assert text(response) =~ "find"
  end

  test "only series one may change are suggested", ctx do
    other = series_fixture(ctx.guild, member_fixture(ctx.guild), %{title: "Not mine"})

    suggest = fn member, typed ->
      path = ["tabletime", "series", "pause"]
      choices = choices(interact(autocomplete(ctx.guild, path, {"series", typed}, member)))
      Enum.map(choices, & &1["value"])
    end

    assert suggest.(ctx.member, "") == [ctx.series.id]
    assert suggest.(ctx.member, "BOARD") == [ctx.series.id]
    assert suggest.(ctx.member, "zzz") == []

    moderator = discord_member(%{permissions: 1 <<< 33})
    assert Enum.sort(suggest.(moderator, "")) == Enum.sort([ctx.series.id, other.id])
  end
end
