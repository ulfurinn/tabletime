defmodule TableTime.Discord.MembershipRefresh do
  @moduledoc """
  Brings a membership up to date with Discord between logins, with the bot's
  token: nickname, roles and permissions. Someone who left the server loses
  their membership, and with it their access.
  """

  alias TableTime.Accounts
  alias TableTime.Accounts.GuildMembership
  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Permissions

  @unknown_member 10_007

  @spec run(String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(membership_id) do
    membership =
      Ash.get!(GuildMembership, membership_id, authorize?: false, load: [:user, :guild])

    guild_id = membership.guild.discord_id
    user_id = membership.user.discord_id

    with {:ok, guild} <- API.guild(guild_id),
         {:ok, member} <- API.member(guild_id, user_id) do
      update(membership, member, guild)
    else
      {:error, %Error{kind: :gone, code: @unknown_member}} ->
        Ash.destroy!(membership, authorize?: false)

      {:error, %Error{retry_after: seconds}} when is_integer(seconds) ->
        {:snooze, seconds}

      {:error, error} ->
        {:error, error}
    end
  end

  defp update(membership, member, guild) do
    permissions =
      Permissions.compute(
        membership.user.discord_id,
        Enum.map(member["roles"], &String.to_integer/1),
        Enum.map(guild["roles"], &integers(&1, ["id", "permissions"])),
        integers(guild, ["id", "owner_id"])
      )

    Accounts.sync_guild_membership!(
      %{
        user_id: membership.user_id,
        guild_id: membership.guild_id,
        nickname: member["nick"],
        roles: member["roles"],
        manage_events?: Permissions.manage_events?(permissions),
        manage_guild?: Permissions.manage_guild?(permissions)
      },
      authorize?: false
    )

    :ok
  end

  defp integers(map, keys),
    do: Map.new(keys, &{String.to_existing_atom(&1), String.to_integer(map[&1])})
end
