defmodule TableTime.Accounts do
  @moduledoc """
  Users (global, one per Discord account) and their memberships in guilds.
  """

  use Ash.Domain,
    otp_app: :table_time

  resources do
    resource TableTime.Accounts.Token

    resource TableTime.Accounts.User do
      define :upsert_user_from_discord, action: :upsert_from_discord
      define :get_user, action: :read, get_by: [:id]
      define :get_user_by_ics_token, action: :read, get_by: [:ics_token]
      define :set_user_timezone, action: :set_timezone, args: [:timezone]
      define :rotate_user_ics_token, action: :rotate_ics_token
    end

    resource TableTime.Accounts.UserIdentity

    resource TableTime.Accounts.GuildMembership do
      define :sync_guild_membership, action: :sync
      define :sync_guild_membership_profile, action: :sync_profile
      define :list_guild_memberships, action: :read
    end
  end
end
