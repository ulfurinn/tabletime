defmodule TableTime.Discord.BotTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias TableTime.Discord.Bot

  test "starts nothing where the bot is disabled" do
    assert Bot.children(false, "token") == []
  end

  test "starts nothing without a token, and says so" do
    log =
      capture_log(fn ->
        assert Bot.children(true, nil) == []
        assert Bot.children(true, "") == []
      end)

    assert log =~ "DISCORD_TOKEN"
  end

  test "starts the bot with the non-privileged intents" do
    # A token's first part is the base64-encoded bot ID.
    token = Base.encode64("12345678901234567") <> ".a.b"

    assert [{Nostrum.Bot, options}] = Bot.children(true, token)
    assert options.intents == [:guilds, :guild_scheduled_events]
    assert options.consumer == TableTime.Discord.Consumer
    assert options.wrapped_token.() == token
  end
end
