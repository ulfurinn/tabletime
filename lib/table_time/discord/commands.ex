defmodule TableTime.Discord.Commands do
  @moduledoc """
  The slash commands, as data: names, nesting and options, each mapped to an
  intent. Handlers are chosen by intent and never look at the command's path,
  so the layout can change here alone. It's provisional until people have used
  it for a while.

  Registering replaces the whole set, so renamed and removed commands
  disappear by themselves.
  """

  require Logger

  alias TableTime.Discord.API
  alias TableTime.Discord.Permissions
  alias TableTime.Discord.SeriesInput

  @type intent ::
          :setup
          | :book
          | :edit
          | :cancel
          | :list_sessions
          | :calendar
          | :list_series
          | :new_series
          | :edit_series
          | :pause_series
          | :resume_series
          | :end_series
          | :new_poll
          | :poll_session
          | :close_poll
          | :cancel_poll

  # Discord's codes.
  @subcommand 1
  @subcommand_group 2
  @string 3
  @user 6
  @channel 7
  @text_channel 0
  @in_servers 0

  @doc "The commands, as Discord's API takes them."
  @spec definitions() :: [map()]
  def definitions do
    for command <- tree() do
      %{
        name: command.name,
        description: command.description,
        type: 1,
        contexts: [@in_servers],
        integration_types: [0],
        options: options(command)
      }
      |> Map.merge(Map.take(command, [:default_member_permissions]))
    end
  end

  @doc "The intent of a command's path, e.g. `[\"tabletime\", \"book\"]`."
  @spec resolve([String.t()]) :: {:ok, intent()} | :error
  def resolve(path) do
    Enum.find_value(tree(), :error, &find(&1, path))
  end

  defp find(%{name: name, subcommands: subcommands}, [name | rest]),
    do: Enum.find_value(subcommands, &find(&1, rest))

  defp find(%{name: name, intent: intent}, [name]), do: {:ok, intent}
  defp find(_command, _path), do: nil

  @doc """
  Registers the commands: `:global`, or in each of `guild_ids`, where changes
  show at once. In the latter case the global set is emptied, so that no
  command shows twice.
  """
  @spec register(:global | :guilds, [integer()]) :: :ok
  def register(:global, _guild_ids), do: log(API.put_global_commands(definitions()), "globally")

  def register(:guilds, guild_ids) do
    log(API.put_global_commands([]), "globally")

    for id <- guild_ids,
        do: log(API.put_guild_commands(id, definitions()), "in server #{id}")

    :ok
  end

  defp log({:ok, _}, _where), do: :ok

  defp log({:error, error}, where) do
    Logger.error("Couldn't register slash commands #{where}: #{Exception.message(error)}")
  end

  defp tree do
    [
      %{
        name: "tabletime",
        description: "Book and manage game sessions",
        subcommands: [
          %{
            name: "book",
            intent: :book,
            description: "Book a session",
            options: [
              %{
                name: "venue",
                description: "Where; type a new name to add it",
                type: @string,
                required: true,
                autocomplete: true
              }
              | session_fields()
            ]
          },
          %{
            name: "edit",
            intent: :edit,
            description: "Change a session you host",
            options: [
              session_option("The session to change"),
              %{
                name: "venue",
                description: "Move it to another venue",
                type: @string,
                required: false,
                autocomplete: true
              }
              | session_fields()
            ]
          },
          %{
            name: "cancel",
            intent: :cancel,
            description: "Cancel a session you host",
            options: [session_option("The session to cancel")]
          },
          %{
            name: "sessions",
            intent: :list_sessions,
            description: "List the upcoming sessions",
            options: []
          },
          %{
            name: "calendar",
            intent: :calendar,
            description: "Get sessions in your calendar app",
            options: []
          },
          %{
            name: "series",
            description: "Recurring nights",
            subcommands: [
              %{
                name: "list",
                intent: :list_series,
                description: "List the recurring nights",
                options: []
              },
              %{
                name: "new",
                intent: :new_series,
                description: "Start a series of recurring nights",
                options: [
                  venue_option("Where; type a new name to add it", true),
                  day_option(true),
                  every_option(true),
                  host_option("Who hosts each night; empty to ask for a volunteer")
                ]
              },
              %{
                name: "edit",
                intent: :edit_series,
                description: "Change a series from one of its nights on",
                options: [
                  series_option(),
                  %{
                    name: "from",
                    description: "The first night to change; the next one if empty",
                    type: @string,
                    required: false,
                    autocomplete: true
                  },
                  venue_option("Move it to another venue", false),
                  day_option(false),
                  every_option(false),
                  host_option("Who hosts each night from now on; empty to keep the host")
                ]
              },
              %{
                name: "pause",
                intent: :pause_series,
                description: "Pause a series; its upcoming nights are cancelled",
                options: [series_option()]
              },
              %{
                name: "resume",
                intent: :resume_series,
                description: "Book a paused series' nights again",
                options: [series_option()]
              },
              %{
                name: "end",
                intent: :end_series,
                description: "End a series for good",
                options: [series_option()]
              }
            ]
          },
          %{
            name: "poll",
            description: "Let the group vote on which day a session is",
            subcommands: [
              %{
                name: "new",
                intent: :new_poll,
                description: "Book a session whose day is voted on",
                options: [
                  venue_option("Where; type a new name to add it", true),
                  text_option("title", "What's played, e.g. Game night", 100, true),
                  text_option("days", "The days to vote on, e.g. tue, thu, 20 dec", 200, true),
                  text_option("time", "The time of day, e.g. 19:00–23:00", 100, true),
                  text_option(
                    "closes",
                    "When voting ends, e.g. fri 18:00; by default before the first day",
                    100
                  ),
                  text_option("capacity", "How many can join", 5),
                  text_option("notes", "Anything people should know", 4000)
                ]
              },
              %{
                name: "session",
                intent: :poll_session,
                description: "Let the group vote on a new day for a session",
                options: [
                  session_option("The session to move"),
                  text_option("days", "The days to vote on, e.g. tue, thu, 20 dec", 200, true),
                  text_option(
                    "closes",
                    "When voting ends, e.g. fri 18:00; by default before the first day",
                    100
                  )
                ]
              },
              %{
                name: "close",
                intent: :close_poll,
                description: "Decide on a day now",
                options: [
                  session_option("The session whose poll to close"),
                  %{
                    name: "day",
                    description: "The day to decide on; the most voted if empty",
                    type: @string,
                    required: false,
                    autocomplete: true
                  }
                ]
              },
              %{
                name: "cancel",
                intent: :cancel_poll,
                description: "Cancel a poll; the session keeps its day",
                options: [session_option("The session whose poll to cancel")]
              }
            ]
          }
        ]
      },
      # Separate, because Discord's permission gate works per command.
      %{
        name: "tabletime-setup",
        intent: :setup,
        description: "Set Table Time up in this server",
        default_member_permissions: Permissions.manage_guild_flag(),
        options: [
          %{
            name: "channel",
            description: "Where sessions are posted",
            type: @channel,
            required: true,
            channel_types: [@text_channel]
          },
          %{
            name: "timezone",
            description: "The server's time zone, e.g. Europe/Stockholm",
            type: @string,
            required: true,
            autocomplete: true
          }
        ]
      }
    ]
  end

  defp session_option(description) do
    %{
      name: "session",
      description: description,
      type: @string,
      required: true,
      autocomplete: true
    }
  end

  # A session typed out instead of in the form: with all of title, start and
  # end it's booked at once. The form's lengths, so that it can always open.
  defp session_fields do
    [
      text_option("title", "What's played, e.g. Game night", 100),
      text_option("start", "e.g. fri 19:00, tomorrow 7pm or 4 dec 19:00", 100)
      |> Map.put(:autocomplete, true),
      text_option("end", "e.g. 23:00 or +4h", 100) |> Map.put(:autocomplete, true),
      text_option("capacity", "How many can join", 5),
      text_option("notes", "Anything people should know", 4000)
    ]
  end

  defp text_option(name, description, max_length, required? \\ false) do
    %{
      name: name,
      description: description,
      type: @string,
      required: required?,
      max_length: max_length
    }
  end

  defp series_option do
    %{
      name: "series",
      description: "The series",
      type: @string,
      required: true,
      autocomplete: true
    }
  end

  defp venue_option(description, required?) do
    %{
      name: "venue",
      description: description,
      type: @string,
      required: required?,
      autocomplete: true
    }
  end

  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  defp day_option(required?) do
    %{
      name: "day",
      description: "Which day of the week",
      type: @string,
      required: required?,
      choices: Enum.with_index(@weekdays, &%{name: &1, value: to_string(&2 + 1)})
    }
  end

  defp every_option(required?) do
    %{
      name: "every",
      description: "How often",
      type: @string,
      required: required?,
      choices: for({name, value} <- SeriesInput.every_choices(), do: %{name: name, value: value})
    }
  end

  defp host_option(description) do
    %{
      name: "host",
      description: description,
      type: @user,
      required: false
    }
  end

  defp options(%{subcommands: subcommands}), do: Enum.map(subcommands, &subcommand/1)
  defp options(%{options: options}), do: options

  defp subcommand(%{subcommands: _} = group) do
    group
    |> Map.take([:name, :description])
    |> Map.merge(%{type: @subcommand_group, options: options(group)})
  end

  defp subcommand(subcommand),
    do: subcommand |> Map.take([:name, :description, :options]) |> Map.put(:type, @subcommand)
end
