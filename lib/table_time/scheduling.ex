defmodule TableTime.Scheduling do
  @moduledoc """
  Guilds (Discord servers) and everything booked in them: sessions, venues,
  participants and interest.

  Everything except `Guild` is multitenant on `guild_id`, so every call into
  it needs a `tenant:` (a guild or its id).
  """

  use Ash.Domain,
    otp_app: :table_time

  resources do
    resource TableTime.Scheduling.Guild do
      define :provision_guild, action: :provision, args: [:discord_id, :name]
      define :get_guild, action: :read, get_by: [:id]
      define :update_guild_settings, action: :update_settings
      define :rotate_guild_ics_token, action: :rotate_ics_token
    end

    resource TableTime.Scheduling.Venue do
      define :create_venue, action: :create
      define :update_venue, action: :update
      define :list_venues, action: :read
    end

    resource TableTime.Scheduling.Session do
      define :create_session, action: :create
      define :update_session, action: :update
      define :get_session, action: :read, get_by: [:id]
      define :list_sessions, action: :read
      define :list_upcoming_sessions, action: :upcoming
      define :cancel_session, action: :cancel
      define :complete_session, action: :complete
    end
  end
end
