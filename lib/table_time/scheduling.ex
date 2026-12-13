defmodule TableTime.Scheduling do
  @moduledoc """
  Guilds (Discord servers) and everything booked in them: sessions, series,
  venues, participants, interest, and polls on a session's day.

  Everything except `Guild` is multitenant on `guild_id`, so every call into
  it needs a `tenant:` (a guild or its id).
  """

  use Ash.Domain,
    otp_app: :table_time

  @doc """
  Today's date in the time zone `tz`. Series and polls deal in local days,
  which a server running on UTC is a day ahead of or behind for hours on end.
  """
  @spec today(String.t()) :: Date.t()
  def today(tz), do: tz |> DateTime.now!() |> DateTime.to_date()

  @doc """
  Whether a session starting at `starts_at` is inside the guild's
  late-change window right now, so that moving or cancelling it would be a
  late change.
  """
  @spec within_late_window?(DateTime.t(), map()) :: boolean()
  def within_late_window?(starts_at, guild) do
    DateTime.diff(starts_at, DateTime.utc_now(), :hour) < guild.late_change_window_hours
  end

  @doc """
  The PubSub topic a guild's changes are broadcast on: `:sessions` (sessions,
  participants and interest), `:series`, `:venues`, or `:feed` (a new link to
  its calendar feed).
  """
  @spec topic(Ash.ToTenant.t(), :sessions | :series | :venues | :feed) :: String.t()
  def topic(guild, kind) when kind in [:sessions, :series, :venues, :feed] do
    "guild:#{Ash.ToTenant.to_tenant(guild, __MODULE__.Session)}:#{kind}"
  end

  resources do
    resource TableTime.Scheduling.Guild do
      define :provision_guild, action: :provision, args: [:discord_id, :name]
      define :get_guild, action: :read, get_by: [:id]
      define :get_guild_by_discord_id, action: :read, get_by: [:discord_id]
      define :get_guild_by_ics_token, action: :read, get_by: [:ics_token]
      define :list_guilds, action: :read, default_options: [query: [sort: [name: :asc]]]
      define :update_guild_settings, action: :update_settings
      define :setup_guild, action: :setup
      define :deactivate_guild, action: :deactivate
      define :rotate_guild_ics_token, action: :rotate_ics_token
    end

    resource TableTime.Scheduling.Venue do
      define :create_venue, action: :create
      define :update_venue, action: :update
      define :merge_venue, action: :merge, args: [:into_id]
      define :list_venues, action: :read
    end

    resource TableTime.Scheduling.Series do
      define :create_series, action: :create
      define :update_series, action: :update
      define :get_series, action: :read, get_by: [:id]
      define :list_series, action: :read, default_options: [query: [sort: [title: :asc]]]
      define :pause_series, action: :pause
      define :resume_series, action: :resume
      define :end_series, action: :end_series
    end

    resource TableTime.Scheduling.Session do
      define :create_session, action: :create
      define :book_undecided, action: :create_undecided
      define :update_session, action: :update
      define :get_session, action: :read, get_by: [:id]
      define :list_sessions, action: :read
      define :list_upcoming_sessions, action: :upcoming
      define :list_series_nights, action: :upcoming_in_series, args: [:series_id]
      define :list_calendar_sessions, action: :calendar
      define :list_my_calendar_sessions, action: :my_calendar
      define :cancel_session, action: :cancel
      define :claim_host, action: :claim_host
      define :complete_session, action: :complete
    end

    resource TableTime.Scheduling.Participant do
      define :join_session, action: :join, args: [:session_id]
      define :leave_session, action: :leave
      define :list_participants, action: :read
    end

    resource TableTime.Scheduling.Interest do
      define :mark_interested, action: :mark_interested, args: [:session_id]
      define :unmark_interested, action: :unmark_interested
      define :list_interests, action: :read
    end

    resource TableTime.Scheduling.DatePoll do
      define :open_date_poll, action: :open
      define :get_open_poll, action: :open_for_session, args: [:session_id]
      define :decide_date_poll, action: :decide
      define :cancel_date_poll, action: :cancel
    end

    resource TableTime.Scheduling.DatePollOption

    resource TableTime.Scheduling.EventPrompt
    resource TableTime.Scheduling.PromptList

    resource TableTime.Scheduling.DatePollVote do
      define :toggle_day_vote, action: :toggle, args: [:option_id]
    end
  end
end
