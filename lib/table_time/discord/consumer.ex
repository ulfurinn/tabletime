defmodule TableTime.Discord.Consumer do
  @moduledoc """
  Receives Discord gateway events. This is the only module that knows
  Nostrum's structs: `to_plain/2` turns an event into plain data, and
  `handle_event/1` hands it on.

  Nostrum runs every event in its own task, so events can be handled out of
  order.
  """

  @behaviour Nostrum.Consumer

  alias Nostrum.Cache.GuildCache
  alias Nostrum.Snowflake
  alias TableTime.Discord.Commands
  alias TableTime.Discord.Event
  alias TableTime.Discord.EventWatch
  alias TableTime.Discord.Guilds
  alias TableTime.Discord.Interactions
  alias TableTime.Discord.InterestSync
  alias TableTime.Discord.Permissions

  @event_cancelled 4
  @kinds %{2 => :command, 3 => :component, 4 => :autocomplete, 5 => :modal}

  @impl true
  def handle_event(event) do
    case to_plain(event, &cached_guild/1) do
      {:ready, guild_ids} ->
        Guilds.ready(guild_ids)
        commands = Application.fetch_env!(:table_time, :discord_commands)
        Commands.register(commands[:scope], commands[:guild_ids])

      {:available, guild} ->
        Guilds.available(guild)

      {:removed, guild_id} ->
        Guilds.removed(guild_id)

      {:interest, guild_id, event_id} ->
        InterestSync.request(guild_id, event_id)

      {:event_removed, guild_id, event_id} ->
        Event.removed(guild_id, event_id)

      {:event_changed, guild_id, event} ->
        EventWatch.changed(guild_id, event)

      {:interaction, interaction} ->
        Interactions.handle(interaction)

      :ignore ->
        :ok
    end
  end

  @doc """
  The event as plain data. `guild_lookup` gives the cached guild, whose roles
  a member's permissions are computed from.
  """
  def to_plain({:READY, ready, _}, _lookup),
    do: {:ready, Enum.map(ready.guilds, &Snowflake.cast!(&1.id))}

  def to_plain({name, guild, _}, _lookup) when name in [:GUILD_CREATE, :GUILD_AVAILABLE],
    do: {:available, %{id: guild.id, name: guild.name}}

  def to_plain({:GUILD_UPDATE, {_old, guild}, _}, _lookup),
    do: {:available, %{id: guild.id, name: guild.name}}

  # `unavailable` means an outage on Discord's side, not a removal.
  def to_plain({:GUILD_DELETE, {%{id: id}, false}, _}, _lookup), do: {:removed, id}

  def to_plain({name, event, _}, _lookup)
      when name in [:GUILD_SCHEDULED_EVENT_USER_ADD, :GUILD_SCHEDULED_EVENT_USER_REMOVE],
      do: {:interest, event.guild_id, event.guild_scheduled_event_id}

  def to_plain({:GUILD_SCHEDULED_EVENT_DELETE, event, _}, _lookup),
    do: {:event_removed, event.guild_id, event.id}

  def to_plain({:GUILD_SCHEDULED_EVENT_UPDATE, %{status: @event_cancelled} = event, _}, _lookup),
    do: {:event_removed, event.guild_id, event.id}

  def to_plain({name, event, _}, _lookup)
      when name in [:GUILD_SCHEDULED_EVENT_CREATE, :GUILD_SCHEDULED_EVENT_UPDATE],
      do: {:event_changed, event.guild_id, event_fields(event)}

  def to_plain({:INTERACTION_CREATE, %{guild_id: nil}, _}, _lookup), do: :ignore

  def to_plain({:INTERACTION_CREATE, %{type: type} = interaction, _}, lookup)
      when is_map_key(@kinds, type) do
    data = interaction.data
    {path, options} = command(data.name, data.options || [])

    {:interaction,
     %{
       id: interaction.id,
       token: interaction.token,
       kind: @kinds[type],
       guild_id: interaction.guild_id,
       path: path,
       options: Map.new(options, &{&1.name, &1.value}),
       focused: Enum.find_value(options, &(&1.focused && {&1.name, &1.value})),
       custom_id: data.custom_id,
       fields: fields(data.components || []),
       member: member(interaction, lookup),
       users: resolved_members(data.resolved)
     }}
  end

  def to_plain(_event, _lookup), do: :ignore

  # As the REST API has it, for `TableTime.Discord.EventFields.from_gateway/1`.
  defp event_fields(event) do
    %{
      "id" => event.id,
      "name" => event.name,
      "description" => event.description,
      "scheduled_start_time" => iso(event.scheduled_start_time),
      "scheduled_end_time" => iso(event.scheduled_end_time),
      "status" => event.status,
      "entity_type" => event.entity_type,
      "entity_metadata" =>
        event.entity_metadata && %{"location" => event.entity_metadata.location}
    }
  end

  defp iso(nil), do: nil
  defp iso(time), do: DateTime.to_iso8601(time)

  defp command(name, [%{type: 2} = group]) do
    {path, options} = command(group.name, group.options || [])
    {[name | path], options}
  end

  defp command(name, [%{type: 1} = subcommand]),
    do: {[name, subcommand.name], subcommand.options || []}

  defp command(name, options), do: {[name], options}

  # A modal's text inputs, each in its own row.
  defp fields(rows) do
    for row <- rows, input <- row.components || [], into: %{}, do: {input.custom_id, input.value}
  end

  defp member(%{member: member, user: user, guild_id: guild_id}, lookup) do
    %{
      discord_id: user.id,
      username: user.username,
      global_name: user.global_name,
      avatar: user.avatar,
      nick: member.nick,
      roles: member.roles || [],
      permissions: permissions(user.id, member.roles || [], lookup.(guild_id))
    }
  end

  # Members picked in USER options, by Discord ID. Only people in the server
  # who aren't bots: Discord also resolves people who have left. Their
  # permissions aren't needed, as they aren't the ones acting.
  defp resolved_members(%{users: users, members: members}) when is_map(users) do
    for {id, user} <- users,
        member = (members || %{})[id],
        member != nil and user.bot != true,
        into: %{} do
      {id,
       %{
         discord_id: user.id,
         username: user.username,
         global_name: user.global_name,
         avatar: user.avatar,
         nick: member.nick,
         roles: member.roles || [],
         permissions: nil
       }}
    end
  end

  defp resolved_members(_resolved), do: %{}

  defp permissions(_user_id, _role_ids, nil), do: nil

  defp permissions(user_id, role_ids, guild),
    do: Permissions.compute(user_id, role_ids, Map.values(guild.roles), guild)

  defp cached_guild(guild_id) do
    case GuildCache.get(guild_id) do
      {:ok, guild} -> guild
      {:error, _} -> nil
    end
  end
end
