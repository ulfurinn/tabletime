defmodule TableTime.Discord.SeriesSyncTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  setup do
    stub_rest(fn
      :get, ["guilds", _, "scheduled-events", _], _ ->
        {200, %{}}

      :post, ["guilds", _, "scheduled-events"], _ ->
        {200, %{"id" => to_string(System.unique_integer([:positive]))}}

      :post, ["channels", _, "messages"], _ ->
        {200, %{"id" => "600"}}

      :patch, _, _ ->
        {200, %{}}
    end)

    guild = set_up_guild_fixture(%{booking_channel_id: 700})
    %{guild: guild, owner: member_fixture(guild)}
  end

  defp nights(ctx, series) do
    Session
    |> Ash.Query.filter(series_id == ^series.id)
    |> Ash.Query.sort(starts_at: :asc)
    |> Ash.read!(tenant: ctx.guild, authorize?: false)
  end

  defp posted(nights), do: Enum.filter(nights, &(&1.discord_event_id != nil))

  defp sync, do: AshOban.Test.schedule_and_run_triggers({Session, :sync_discord})

  test "only the next two nights go to Discord", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    sync()

    [first, second | rest] = nights(ctx, series)
    assert posted([first, second]) |> length() == 2
    assert posted(rest) == []
  end

  test "the next night goes up once the first is over", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    sync()

    [first, _second, third | _] = nights(ctx, series)
    TableTime.TimeTravel.ended(first, 1)
    sync()

    assert Ash.reload!(third, tenant: ctx.guild, authorize?: false).discord_event_id != nil
  end

  test "the server chooses how many", ctx do
    guild =
      Scheduling.update_guild_settings!(ctx.guild, %{series_discord_lookahead: 3},
        authorize?: false
      )

    series = series_fixture(guild, ctx.owner)
    sync()

    assert length(posted(nights(ctx, series))) == 3
  end

  test "a night already on Discord stays in step after the window shrinks", ctx do
    series = series_fixture(ctx.guild, ctx.owner)
    sync()

    [_first, second | _] = nights(ctx, series)

    Scheduling.update_guild_settings!(ctx.guild, %{series_discord_lookahead: 1},
      authorize?: false
    )

    Scheduling.update_session!(second, %{title: "Changed"}, tenant: ctx.guild, authorize?: false)
    sync()

    second =
      Ash.load!(Ash.reload!(second, tenant: ctx.guild, authorize?: false), [:needs_discord_sync?],
        tenant: ctx.guild,
        authorize?: false
      )

    refute second.needs_discord_sync?
  end

  test "one-off sessions are posted as before", ctx do
    session = session_fixture(ctx.guild, ctx.owner)
    sync()

    assert Ash.reload!(session, tenant: ctx.guild, authorize?: false).discord_event_id != nil
  end
end
