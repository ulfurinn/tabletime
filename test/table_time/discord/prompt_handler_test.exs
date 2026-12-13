defmodule TableTime.Discord.PromptHandlerTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Scheduling.EventPrompt

  setup do
    stub_rest(fn :post, ["interactions" | _], _ -> {204, nil} end)
    guild = set_up_guild_fixture()
    creator = discord_member()

    prompt =
      Ash.Seed.seed!(EventPrompt, %{
        guild_id: guild.id,
        discord_event_id: 900,
        creator_discord_id: creator.discord_id,
        name: "Friday games",
        status: :open,
        sync_version: 2,
        discord_synced_version: 2
      })

    %{guild: guild, creator: creator, prompt: prompt}
  end

  defp press(ctx, action, member),
    do: interact(component(ctx.guild, "prompt:#{action}:#{ctx.prompt.id}", member))

  defp status(ctx), do: Ash.get!(EventPrompt, ctx.prompt.id, tenant: ctx.guild, authorize?: false)

  describe "Not a game session" do
    test "the creator may say so", ctx do
      assert text(press(ctx, "dismiss", ctx.creator)) == "OK, I'll leave it alone."

      prompt = status(ctx)
      assert prompt.status == :dismissed
      assert prompt.sync_version > ctx.prompt.sync_version
    end

    test "so may a moderator", ctx do
      press(ctx, "dismiss", discord_member(%{permissions: 1 <<< 33}))
      assert status(ctx).status == :dismissed
    end

    test "nobody else may", ctx do
      assert text(press(ctx, "dismiss", discord_member())) == "You're not allowed to do that."
      assert status(ctx).status == :open
    end

    test "pressing it again is answered politely", ctx do
      press(ctx, "dismiss", ctx.creator)
      assert text(press(ctx, "dismiss", ctx.creator)) == "That's been answered already."
    end
  end

  describe "Manage it" do
    test "the creator may press it, and the session is set up", ctx do
      assert text(press(ctx, "manage", ctx.creator)) == "Setting it up…"

      prompt = status(ctx)
      assert prompt.status == :adopting
      assert prompt.pressed_by_id != nil
    end

    test "nobody else may", ctx do
      assert text(press(ctx, "manage", discord_member())) == "You're not allowed to do that."
      assert status(ctx).status == :open
    end

    test "a moderator may press it again once the bot has the permission", ctx do
      Ash.Seed.update!(ctx.prompt, %{missing_permission?: true})

      press(ctx, "manage", discord_member(%{permissions: 1 <<< 33}))

      prompt = status(ctx)
      assert prompt.status == :adopting
      refute prompt.missing_permission?
    end
  end
end
