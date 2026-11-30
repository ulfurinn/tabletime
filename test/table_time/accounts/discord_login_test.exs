defmodule TableTime.Accounts.DiscordLoginTest do
  use TableTime.DataCase, async: true

  import TableTime.DiscordStub

  alias TableTime.Accounts
  alias TableTime.Accounts.User

  defp register(user_info) do
    User
    |> Ash.Changeset.for_create(
      :register_with_discord,
      %{user_info: user_info, oauth_tokens: %{"access_token" => "token"}},
      context: %{private: %{ash_authentication?: true}}
    )
    |> Ash.create()
  end

  setup do
    stub_discord(user_guilds: [discord_guild(5, "Meeples")], bot_guild_ids: ["5"])
    :ok
  end

  test "creates the user from the Discord profile and syncs memberships" do
    {:ok, user} =
      register(%{"id" => "900", "username" => "kim", "global_name" => "Kim", "avatar" => "abc"})

    assert user.discord_id == 900
    assert user.global_name == "Kim"
    assert user.__metadata__.token

    assert [%{guild_id: _}] = Accounts.list_guild_memberships!(actor: user)
  end

  test "a returning login finds the same user and refreshes the profile" do
    {:ok, first} = register(%{"id" => "901", "username" => "old"})
    {:ok, second} = register(%{"id" => "901", "username" => "new"})

    assert second.id == first.id
    assert second.username == "new"
  end

  test "a user created on the fly by the bot logs in as themselves" do
    bot_made =
      Accounts.upsert_user_from_discord!(%{discord_id: 902, username: "kim"}, authorize?: false)

    {:ok, user} = register(%{"id" => "902", "username" => "kim"})

    assert user.id == bot_made.id
  end

  test "using the bot later keeps the login's tokens" do
    {:ok, user} = register(%{"id" => "903", "username" => "kim"})

    Accounts.upsert_user_from_discord!(%{discord_id: 903, username: "kim"}, authorize?: false)

    assert [%{access_token: "token"}] =
             Accounts.UserIdentity
             |> Ash.read!(authorize?: false)
             |> Enum.filter(&(&1.user_id == user.id))
  end
end
