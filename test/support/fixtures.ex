defmodule TableTime.Fixtures do
  @moduledoc """
  Test data built through the real actions, with authorization skipped.
  """

  alias TableTime.Accounts
  alias TableTime.Scheduling

  def unique_discord_id, do: System.unique_integer([:positive, :monotonic]) + 100_000

  def guild_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)

    guild =
      Scheduling.provision_guild!(
        Map.get(attrs, :discord_id, unique_discord_id()),
        Map.get(attrs, :name, "Guild"),
        authorize?: false
      )

    case Map.take(attrs, [:default_timezone, :late_change_window_hours]) do
      settings when settings == %{} -> guild
      settings -> Scheduling.update_guild_settings!(guild, settings, authorize?: false)
    end
  end

  def user_fixture(attrs \\ %{}) do
    discord_id = unique_discord_id()

    Accounts.upsert_user_from_discord!(
      Enum.into(attrs, %{discord_id: discord_id, username: "user#{discord_id}"}),
      authorize?: false
    )
  end

  def membership_fixture(user, guild, attrs \\ %{}) do
    Accounts.sync_guild_membership!(
      Enum.into(attrs, %{user_id: user.id, guild_id: guild.id}),
      authorize?: false
    )
  end

  @doc "A user who is a member of `guild`."
  def member_fixture(guild, attrs \\ %{}) do
    {membership_attrs, user_attrs} = attrs |> Map.new() |> Map.split([:manage_events?, :nickname])
    user = user_fixture(user_attrs)
    membership_fixture(user, guild, membership_attrs)
    user
  end
end
