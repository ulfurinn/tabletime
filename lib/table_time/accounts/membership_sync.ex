defmodule TableTime.Accounts.MembershipSync do
  @moduledoc """
  Brings a user's guild memberships in line with Discord, at login.

  The user's guilds are intersected with the bot's: only servers that have
  the bot count. Each of those is provisioned as a `Guild` (created or
  renamed), the user's membership in it is upserted, and memberships in
  guilds the user left (or the bot left) are deleted, which revokes access.

  `manage_events?` comes from the `permissions` bitfield Discord returns for
  each of the user's guilds: the owner, Administrator, or Manage Events.
  """

  import Bitwise

  require Ash.Query

  alias TableTime.Accounts
  alias TableTime.Accounts.GuildMembership
  alias TableTime.Discord.API
  alias TableTime.Scheduling

  @administrator 1 <<< 3
  @manage_events 1 <<< 33

  @spec sync(Accounts.User.t(), String.t()) :: :ok | {:error, term()}
  def sync(user, access_token) do
    with {:ok, user_guilds} <- API.current_user_guilds(access_token),
         {:ok, bot_guilds} <- API.bot_guilds() do
      bot_ids = MapSet.new(bot_guilds, & &1["id"])
      shared = Enum.filter(user_guilds, &MapSet.member?(bot_ids, &1["id"]))

      guild_ids = Enum.map(shared, &sync_one(user, access_token, &1))
      drop_others(user, guild_ids)
    end
  end

  @doc false
  def manage_events?(%{"owner" => true}), do: true

  def manage_events?(%{"permissions" => permissions}) do
    bits = String.to_integer(permissions)
    (bits &&& (@administrator ||| @manage_events)) != 0
  end

  def manage_events?(_), do: false

  defp sync_one(user, access_token, discord_guild) do
    discord_id = String.to_integer(discord_guild["id"])

    guild =
      Scheduling.provision_guild!(discord_id, discord_guild["name"], authorize?: false)

    # Nickname and roles are nice to have; a failure (such as this endpoint's
    # tight rate limit) shouldn't block the login.
    member =
      case API.current_user_member(access_token, discord_id) do
        {:ok, member} -> member
        {:error, _} -> %{}
      end

    Accounts.sync_guild_membership!(
      %{
        user_id: user.id,
        guild_id: guild.id,
        nickname: member["nick"],
        roles: member["roles"] || [],
        manage_events?: manage_events?(discord_guild)
      },
      authorize?: false
    )

    guild.id
  end

  defp drop_others(user, keep_guild_ids) do
    user_id = user.id

    GuildMembership
    |> Ash.Query.filter(user_id == ^user_id and guild_id not in ^keep_guild_ids)
    |> Ash.bulk_destroy!(:destroy, %{}, authorize?: false, strategy: [:atomic, :stream])

    :ok
  end
end
