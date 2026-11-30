defmodule TableTimeWeb.GuildScope do
  @moduledoc """
  An `on_mount` hook for the guild pages (`/g/:guild_id/...`). Loads the
  guilds the user is a member of (Guild's read policy does the filtering),
  picks the one in the URL, and assigns:

    * `:current_guild` - the guild, also the tenant for every call
    * `:guilds` - the user's guilds, for the server switcher
    * `:moderator?` - whether the user may manage events there

  Users who aren't members are sent home. Must come after
  `{TableTimeWeb.LiveUserAuth, :live_user_required}`.
  """

  use TableTimeWeb, :verified_routes

  import Phoenix.Component
  import Phoenix.LiveView

  require Ash.Query

  alias TableTime.Accounts.GuildMembership

  def on_mount(:default, %{"guild_id" => guild_id}, _session, socket) do
    user = socket.assigns.current_user
    guilds = TableTime.Scheduling.list_guilds!(actor: user)

    case Enum.find(guilds, &(&1.id == guild_id)) do
      nil ->
        {:halt,
         socket
         |> put_flash(:error, "That server isn't available to you.")
         |> redirect(to: ~p"/")}

      guild ->
        {:cont,
         assign(socket,
           current_guild: guild,
           guilds: guilds,
           moderator?: moderator?(user, guild)
         )}
    end
  end

  defp moderator?(user, guild) do
    user_id = user.id
    guild_id = guild.id

    GuildMembership
    |> Ash.Query.filter(user_id == ^user_id and guild_id == ^guild_id and manage_events?)
    |> Ash.exists?(actor: user)
  end
end
