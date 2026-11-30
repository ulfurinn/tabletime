defmodule TableTime.DiscordStub do
  @moduledoc """
  Stubs the Discord REST API (`TableTime.Discord.API`) for a test.

      stub_discord(
        user_guilds: [%{"id" => "1", "name" => "A", "owner" => false, "permissions" => "0"}],
        bot_guild_ids: ["1"],
        members: %{"1" => %{"nick" => "Kim", "roles" => ["9"]}}
      )
  """

  import Plug.Conn

  def stub_discord(opts) do
    user_guilds = Keyword.get(opts, :user_guilds, [])
    bot_guilds = Enum.map(Keyword.get(opts, :bot_guild_ids, []), &%{"id" => &1, "name" => "Bot"})
    members = Keyword.get(opts, :members, %{})

    Req.Test.stub(TableTime.Discord.API, fn conn ->
      bot? = get_req_header(conn, "authorization") == ["Bot test-bot-token"]

      case {bot?, conn.path_info} do
        {true, ["api", "v10", "users", "@me", "guilds"]} ->
          Req.Test.json(conn, bot_guilds)

        {false, ["api", "v10", "users", "@me", "guilds"]} ->
          Req.Test.json(conn, user_guilds)

        {false, ["api", "v10", "users", "@me", "guilds", id, "member"]} ->
          case Map.fetch(members, id) do
            {:ok, member} -> Req.Test.json(conn, member)
            :error -> conn |> put_status(429) |> Req.Test.json(%{"message" => "rate limited"})
          end
      end
    end)
  end

  def discord_guild(id, name, opts \\ []) do
    %{
      "id" => to_string(id),
      "name" => name,
      "owner" => Keyword.get(opts, :owner, false),
      "permissions" => to_string(Keyword.get(opts, :permissions, 0))
    }
  end
end
