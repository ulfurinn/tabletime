defmodule TableTime.Discord.Identity do
  @moduledoc """
  Who someone on Discord is in Table Time. Everyone is recorded on first
  contact, and their profile and permissions are refreshed every time.

  What they may then do is up to the actions' policies, with this user as the
  actor.
  """

  alias TableTime.Accounts
  alias TableTime.Discord.Permissions

  @type member :: %{
          discord_id: integer(),
          username: String.t(),
          global_name: String.t() | nil,
          avatar: String.t() | nil,
          nick: String.t() | nil,
          roles: [integer()],
          permissions: non_neg_integer() | nil
        }

  @doc "The user a guild member is, with their membership up to date."
  @spec actor(map(), member()) :: Accounts.User.t()
  def actor(guild, member) do
    user =
      member
      |> Map.take([:discord_id, :username, :global_name, :avatar])
      |> Accounts.upsert_user_from_discord!(authorize?: false)

    profile = %{
      user_id: user.id,
      guild_id: guild.id,
      nickname: member.nick,
      roles: Enum.map(member.roles, &to_string/1)
    }

    sync_membership(profile, member.permissions)
    user
  end

  @doc """
  A member as the REST API has it: `user` and the guild `member` object.
  Their permissions aren't known; they aren't the ones acting.
  """
  @spec from_rest(map(), map()) :: member()
  def from_rest(user, member) do
    %{
      discord_id: String.to_integer(user["id"]),
      username: user["username"],
      global_name: user["global_name"],
      avatar: user["avatar"],
      nick: member["nick"],
      roles: Enum.map(member["roles"] || [], &String.to_integer/1),
      permissions: nil
    }
  end

  defp sync_membership(profile, nil),
    do: Accounts.sync_guild_membership_profile!(profile, authorize?: false)

  defp sync_membership(profile, permissions) do
    profile
    |> Map.merge(%{
      manage_events?: Permissions.manage_events?(permissions),
      manage_guild?: Permissions.manage_guild?(permissions)
    })
    |> Accounts.sync_guild_membership!(authorize?: false)
  end
end
