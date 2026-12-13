defmodule TableTime.Discord.ConsumerTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Nostrum.Struct.ApplicationCommandInteractionData, as: Data
  alias Nostrum.Struct.ApplicationCommandInteractionDataOption, as: Option
  alias Nostrum.Struct.Component
  alias Nostrum.Struct.Event.Ready
  alias Nostrum.Struct.Guild
  alias Nostrum.Struct.Interaction
  alias Nostrum.Struct.User
  alias TableTime.Discord.Consumer

  @cached_guild %Guild{
    id: 10,
    owner_id: 99,
    roles: %{
      10 => %Guild.Role{id: 10, permissions: 1 <<< 11},
      20 => %Guild.Role{id: 20, permissions: 1 <<< 33}
    }
  }

  defp to_plain(event, guild \\ @cached_guild), do: Consumer.to_plain(event, fn _ -> guild end)

  defp interaction(type, data) do
    {:INTERACTION_CREATE,
     %Interaction{
       id: 1,
       token: "tok",
       type: type,
       guild_id: 10,
       data: data,
       member: %Guild.Member{nick: "Kim", roles: [20], user_id: 5},
       user: %User{id: 5, username: "kim", global_name: "Kim K", avatar: "abc"}
     }, nil}
  end

  test "a subcommand, with its options and who used it" do
    data = %Data{
      name: "tabletime",
      options: [
        %Option{name: "book", type: 1, options: [%Option{name: "venue", type: 3, value: "Café"}]}
      ]
    }

    assert {:interaction, interaction} = to_plain(interaction(2, data))

    assert %{
             id: 1,
             token: "tok",
             kind: :command,
             guild_id: 10,
             path: ["tabletime", "book"],
             options: %{"venue" => "Café"}
           } = interaction

    assert interaction.member == %{
             discord_id: 5,
             username: "kim",
             global_name: "Kim K",
             avatar: "abc",
             nick: "Kim",
             roles: [20],
             permissions: 1 <<< 11 ||| 1 <<< 33
           }
  end

  test "a subcommand in a group" do
    data = %Data{
      name: "tabletime",
      options: [
        %Option{
          name: "series",
          type: 2,
          options: [
            %Option{
              name: "pause",
              type: 1,
              options: [%Option{name: "series", type: 3, value: "x"}]
            }
          ]
        }
      ]
    }

    assert {:interaction, %{path: ["tabletime", "series", "pause"], options: %{"series" => "x"}}} =
             to_plain(interaction(2, data))
  end

  # Someone who isn't in the server, or a bot, isn't a member to pick.
  test "members picked in an option, as members" do
    data = %Data{
      name: "tabletime",
      options: [
        %Option{
          name: "series",
          type: 2,
          options: [
            %Option{name: "new", type: 1, options: [%Option{name: "host", type: 6, value: 42}]}
          ]
        }
      ],
      resolved: %Nostrum.Struct.ApplicationCommandInteractionDataResolved{
        users: %{
          42 => %User{id: 42, username: "ann", global_name: "Ann", avatar: nil},
          43 => %User{id: 43, username: "gone", global_name: nil, avatar: nil},
          44 => %User{id: 44, username: "robot", global_name: nil, avatar: nil, bot: true}
        },
        members: %{
          42 => %Guild.Member{nick: "Annie", roles: [10]},
          44 => %Guild.Member{nick: nil, roles: []}
        }
      }
    }

    assert {:interaction, interaction} = to_plain(interaction(2, data))
    assert interaction.options == %{"host" => 42}

    assert interaction.users == %{
             42 => %{
               discord_id: 42,
               username: "ann",
               global_name: "Ann",
               avatar: nil,
               nick: "Annie",
               roles: [10],
               permissions: nil
             }
           }

    assert {:interaction, %{users: users}} =
             to_plain(interaction(2, %Data{name: "tabletime", options: []}))

    assert users == %{}
  end

  test "a command without subcommands" do
    data = %Data{
      name: "tabletime-setup",
      options: [%Option{name: "channel", type: 7, value: 700}]
    }

    assert {:interaction, %{path: ["tabletime-setup"], options: %{"channel" => 700}}} =
             to_plain(interaction(2, data))
  end

  test "a command without options" do
    data = %Data{name: "tabletime", options: [%Option{name: "sessions", type: 1}]}

    assert {:interaction, %{path: ["tabletime", "sessions"], options: %{}}} =
             to_plain(interaction(2, data))
  end

  test "autocomplete, with what's being typed" do
    data = %Data{
      name: "tabletime",
      options: [
        %Option{
          name: "edit",
          type: 1,
          options: [%Option{name: "session", type: 3, value: "ni", focused: true}]
        }
      ]
    }

    assert {:interaction, %{kind: :autocomplete, focused: {"session", "ni"}}} =
             to_plain(interaction(4, data))
  end

  test "a button" do
    assert {:interaction, %{kind: :component, custom_id: "join:1"}} =
             to_plain(interaction(3, %Data{custom_id: "join:1"}))
  end

  test "a submitted modal" do
    data = %Data{
      custom_id: "book:key",
      components: [
        %Component{components: [%Component{custom_id: "title", value: "Night"}]},
        %Component{components: [%Component{custom_id: "start", value: "fri 19:00"}]}
      ]
    }

    assert {:interaction,
            %{
              kind: :modal,
              custom_id: "book:key",
              fields: %{"title" => "Night", "start" => "fri 19:00"}
            }} = to_plain(interaction(5, data))
  end

  test "permissions are unknown while the guild isn't cached" do
    assert {:interaction, %{member: %{permissions: nil}}} =
             to_plain(interaction(3, %Data{custom_id: "join:1"}), nil)
  end

  test "servers coming and going" do
    guild = %Guild{id: 10, name: "Meeples"}

    assert to_plain({:GUILD_CREATE, guild, nil}) == {:available, %{id: 10, name: "Meeples"}}
    assert to_plain({:GUILD_AVAILABLE, guild, nil}) == {:available, %{id: 10, name: "Meeples"}}

    assert to_plain({:GUILD_UPDATE, {guild, %{guild | name: "New"}}, nil}) ==
             {:available, %{id: 10, name: "New"}}

    assert to_plain({:GUILD_DELETE, {guild, false}, nil}) == {:removed, 10}
  end

  test "an outage isn't a removal" do
    guild = %Guild{id: 10, name: "Meeples"}

    assert to_plain({:GUILD_DELETE, {guild, true}, nil}) == :ignore
    assert to_plain({:GUILD_UNAVAILABLE, %Guild.UnavailableGuild{id: 10}, nil}) == :ignore
    # Not cached: which server it was is unknown until the next READY.
    assert to_plain({:GUILD_DELETE, {nil, false}, nil}) == :ignore
  end

  test "Interested being toggled" do
    event = %{guild_scheduled_event_id: 500, guild_id: 10, user_id: 5}

    assert to_plain({:GUILD_SCHEDULED_EVENT_USER_ADD, event, nil}) == {:interest, 10, 500}
    assert to_plain({:GUILD_SCHEDULED_EVENT_USER_REMOVE, event, nil}) == {:interest, 10, 500}
  end

  test "an event being deleted or cancelled" do
    event = %Guild.ScheduledEvent{id: 500, guild_id: 10, status: 1}

    assert to_plain({:GUILD_SCHEDULED_EVENT_DELETE, event, nil}) == {:event_removed, 10, 500}

    assert to_plain({:GUILD_SCHEDULED_EVENT_UPDATE, %{event | status: 4}, nil}) ==
             {:event_removed, 10, 500}
  end

  test "an event being created or edited, as REST has it" do
    event = %Guild.ScheduledEvent{
      id: 500,
      guild_id: 10,
      creator_id: 5,
      name: "Friday games",
      description: nil,
      scheduled_start_time: ~U[2026-12-20 17:00:00Z],
      scheduled_end_time: ~U[2026-12-20 22:00:00Z],
      status: 1,
      entity_type: 3,
      entity_metadata: %Guild.ScheduledEvent.EntityMetadata{location: "Café"}
    }

    expected = %{
      "id" => 500,
      "name" => "Friday games",
      "description" => nil,
      "scheduled_start_time" => "2026-12-20T17:00:00Z",
      "scheduled_end_time" => "2026-12-20T22:00:00Z",
      "status" => 1,
      "entity_type" => 3,
      "entity_metadata" => %{"location" => "Café"}
    }

    assert to_plain({:GUILD_SCHEDULED_EVENT_CREATE, event, nil}) ==
             {:event_changed, 10, expected}

    # Edited, begun or ended.
    for status <- [1, 2, 3] do
      assert {:event_changed, 10, %{"status" => ^status}} =
               to_plain({:GUILD_SCHEDULED_EVENT_UPDATE, %{event | status: status}, nil})
    end

    voice = %{event | entity_type: 2, entity_metadata: nil, scheduled_end_time: nil}

    assert {:event_changed, 10, %{"entity_metadata" => nil, "scheduled_end_time" => nil}} =
             to_plain({:GUILD_SCHEDULED_EVENT_UPDATE, voice, nil})
  end

  test "READY lists the servers" do
    ready = %Ready{guilds: [%Guild.UnavailableGuild{id: 10}, %Guild.UnavailableGuild{id: "11"}]}
    assert to_plain({:READY, ready, nil}) == {:ready, [10, 11]}
  end

  test "everything else, and interactions outside a server, are ignored" do
    assert to_plain({:TYPING_START, %{}, nil}) == :ignore

    {name, interaction, state} = interaction(3, %Data{custom_id: "join:1"})
    assert to_plain({name, %{interaction | guild_id: nil, member: nil}, state}) == :ignore
    assert Consumer.handle_event({:TYPING_START, %{}, nil}) == :ok
  end
end
