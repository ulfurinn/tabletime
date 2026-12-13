defmodule TableTime.Discord.Permissions do
  @moduledoc """
  Discord's permission bitfields, as far as Table Time uses them.

  `compute/4` derives a member's server-wide permissions from their roles.
  Discord sends them along with interactions too, but Nostrum drops that
  field.
  """

  import Bitwise

  @administrator 1 <<< 3
  @manage_guild 1 <<< 5
  @manage_events 1 <<< 33

  # What the bot needs; the README lists them too.
  @view_channels 1 <<< 10
  @send_messages 1 <<< 11
  @embed_links 1 <<< 14
  @create_public_threads 1 <<< 35
  @send_messages_in_threads 1 <<< 38
  @create_events 1 <<< 44
  # Manage Events too (`@manage_events`): to take over and edit events
  # people make by hand.

  @type role :: %{:id => integer(), :permissions => integer(), optional(atom()) => term()}
  @type guild :: %{:id => integer(), :owner_id => integer(), optional(atom()) => term()}

  @doc """
  A member's permissions in a guild: those of the @everyone role, whose ID is
  the guild's, plus those of their own roles. The owner may do everything.
  """
  @spec compute(integer(), [integer()], [role()], guild()) :: non_neg_integer()
  def compute(user_id, _role_ids, _roles, %{owner_id: user_id}), do: @administrator

  def compute(_user_id, role_ids, roles, guild) do
    own = MapSet.new([guild.id | role_ids])

    for role <- roles, MapSet.member?(own, role.id), reduce: 0 do
      permissions -> permissions ||| role.permissions
    end
  end

  @doc "Whether the permissions allow moderating sessions and venues."
  @spec manage_events?(integer()) :: boolean()
  def manage_events?(permissions), do: any?(permissions, @administrator ||| @manage_events)

  @doc "Whether the permissions allow setting Table Time up in the server."
  @spec manage_guild?(integer()) :: boolean()
  def manage_guild?(permissions), do: any?(permissions, @administrator ||| @manage_guild)

  @doc "The bitfield of a guild from `GET /users/@me/guilds`, with ownership folded in."
  @spec from_user_guild(map()) :: non_neg_integer()
  def from_user_guild(%{"owner" => true}), do: @administrator
  def from_user_guild(%{"permissions" => permissions}), do: String.to_integer(permissions)
  def from_user_guild(_), do: 0

  @doc "Manage Server, as a command's `default_member_permissions`."
  @spec manage_guild_flag() :: String.t()
  def manage_guild_flag, do: Integer.to_string(@manage_guild)

  @doc "The permissions the bot needs."
  @spec bot() :: non_neg_integer()
  def bot do
    @view_channels ||| @send_messages ||| @embed_links ||| @create_public_threads |||
      @send_messages_in_threads ||| @create_events ||| @manage_events
  end

  defp any?(permissions, flags), do: (permissions &&& flags) != 0
end
