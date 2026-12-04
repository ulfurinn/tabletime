defmodule TableTime.Scheduling.SessionHostTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  require Ash.Query

  alias TableTime.Discord.Payloads
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  setup do
    guild = set_up_guild_fixture()
    owner = member_fixture(guild)
    series = series_fixture(guild, owner)

    [night | _] =
      Session
      |> Ash.Query.filter(series_id == ^series.id)
      |> Ash.Query.sort(starts_at: :asc)
      |> Ash.read!(tenant: guild, authorize?: false)

    %{guild: guild, owner: owner, series: series, night: night}
  end

  defp reload(ctx, session), do: Ash.reload!(session, tenant: ctx.guild, authorize?: false)

  describe "claim_host" do
    test "a member takes an unhosted night", ctx do
      member = member_fixture(ctx.guild)

      assert {:ok, claimed} =
               Scheduling.claim_host(ctx.night, actor: member, tenant: ctx.guild)

      assert claimed.host_id == member.id
      assert reload(ctx, ctx.night).sync_version > ctx.night.sync_version
    end

    test "only one member gets it", ctx do
      first = member_fixture(ctx.guild)
      Scheduling.claim_host!(ctx.night, actor: first, tenant: ctx.guild)

      assert {:error, _} =
               Scheduling.claim_host(reload(ctx, ctx.night),
                 actor: member_fixture(ctx.guild),
                 tenant: ctx.guild
               )

      assert {:error, _} =
               Scheduling.claim_host(ctx.night,
                 actor: member_fixture(ctx.guild),
                 tenant: ctx.guild
               )

      assert reload(ctx, ctx.night).host_id == first.id
    end

    test "a one-off session already has a host", ctx do
      session = session_fixture(ctx.guild, ctx.owner)

      assert {:error, _} =
               Scheduling.claim_host(session, actor: member_fixture(ctx.guild), tenant: ctx.guild)
    end

    test "outsiders can't claim", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.claim_host(ctx.night, actor: user_fixture(), tenant: ctx.guild)
    end
  end

  describe "who may edit a night" do
    test "the series owner may edit it while nobody hosts it", ctx do
      assert Ash.can?({ctx.night, :update}, ctx.owner, tenant: ctx.guild)
      refute Ash.can?({ctx.night, :update}, member_fixture(ctx.guild), tenant: ctx.guild)

      claimed =
        Scheduling.claim_host!(ctx.night, actor: member_fixture(ctx.guild), tenant: ctx.guild)

      refute Ash.can?({claimed, :update}, ctx.owner, tenant: ctx.guild)
    end
  end

  describe "on Discord" do
    defp loaded(ctx, session),
      do: Ash.load!(session, Payloads.loads(), tenant: ctx.guild, authorize?: false)

    test "the message asks for a host and has a Host-this button", ctx do
      message = Payloads.message(loaded(ctx, ctx.night), ctx.guild)

      [embed] = message.embeds
      assert %{value: value} = Enum.find(embed.fields, &(&1.name == "Host"))
      assert value =~ "Host this"

      ids = for row <- message.components, button <- row.components, do: button.custom_id
      assert "host:#{ctx.night.id}" in ids
    end

    test "a hosted night has no Host-this button", ctx do
      session = session_fixture(ctx.guild, ctx.owner)
      message = Payloads.message(loaded(ctx, session), ctx.guild)

      ids = for row <- message.components, button <- row.components, do: button.custom_id
      refute "host:#{session.id}" in ids
    end

    test "pressing Host this makes the member the host", ctx do
      stub_rest(fn :post, ["interactions" | _], _ -> {204, nil} end)

      response = interact(component(ctx.guild, "host:#{ctx.night.id}", discord_member()))

      assert text(response) == "You're hosting."
      assert reload(ctx, ctx.night).host_id != nil
    end

    test "a cancelled night says so, and its message doesn't ask for a host", ctx do
      stub_rest(fn :post, ["interactions" | _], _ -> {204, nil} end)
      night = Scheduling.cancel_session!(ctx.night, tenant: ctx.guild, authorize?: false)

      response = interact(component(ctx.guild, "host:#{night.id}", discord_member()))
      assert text(response) == "That night is cancelled."

      [embed] = Payloads.message(loaded(ctx, night), ctx.guild).embeds
      assert %{value: "Nobody"} = Enum.find(embed.fields, &(&1.name == "Host"))
    end
  end

  test "a night that's over can't be claimed", ctx do
    TableTime.TimeTravel.ended(ctx.night, 1)

    assert {:error, _} =
             Scheduling.claim_host(reload(ctx, ctx.night),
               actor: member_fixture(ctx.guild),
               tenant: ctx.guild
             )
  end
end
