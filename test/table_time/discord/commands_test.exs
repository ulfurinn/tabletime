defmodule TableTime.Discord.CommandsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import TableTime.DiscordStub

  alias TableTime.Discord.Commands

  defp command(name), do: Enum.find(Commands.definitions(), &(&1.name == name))

  test "one command with subcommands, and setup on its own" do
    assert Enum.map(Commands.definitions(), & &1.name) == ["tabletime", "tabletime-setup"]

    assert Enum.map(command("tabletime").options, &{&1.type, &1.name}) ==
             [
               {1, "book"},
               {1, "edit"},
               {1, "cancel"},
               {1, "sessions"},
               {1, "calendar"},
               {2, "series"},
               {2, "poll"}
             ]
  end

  # The form's lengths, so that "Try again" can always open it.
  @session_fields [
    %{name: "title", type: 3, required: false, max_length: 100},
    %{name: "start", type: 3, required: false, max_length: 100, autocomplete: true},
    %{name: "end", type: 3, required: false, max_length: 100, autocomplete: true},
    %{name: "capacity", type: 3, required: false, max_length: 5},
    %{name: "notes", type: 3, required: false, max_length: 4000}
  ]

  defp subcommand(name), do: Enum.find(command("tabletime").options, &(&1.name == name))

  defp shape(options) do
    for option <- options,
        do: Map.take(option, [:name, :type, :required, :max_length, :autocomplete])
  end

  test "book takes the venue, and the rest of a session optionally" do
    assert shape(subcommand("book").options) ==
             [%{name: "venue", type: 3, required: true, autocomplete: true} | @session_fields]
  end

  test "edit takes the session, and what to change optionally" do
    assert shape(subcommand("edit").options) ==
             [
               %{name: "session", type: 3, required: true, autocomplete: true},
               %{name: "venue", type: 3, required: false, autocomplete: true}
               | @session_fields
             ]
  end

  test "series is a group of subcommands" do
    group = Enum.find(command("tabletime").options, &(&1.name == "series"))

    assert Enum.map(group.options, &{&1.type, &1.name}) ==
             [{1, "list"}, {1, "new"}, {1, "edit"}, {1, "pause"}, {1, "resume"}, {1, "end"}]

    for name <- ["pause", "resume", "end"] do
      subcommand = Enum.find(group.options, &(&1.name == name))
      assert [%{name: "series", type: 3, required: true, autocomplete: true}] = subcommand.options
    end
  end

  test "series new picks the venue, the rule and a host" do
    group = Enum.find(command("tabletime").options, &(&1.name == "series"))
    new = Enum.find(group.options, &(&1.name == "new"))

    assert [
             %{name: "venue", type: 3, required: true, autocomplete: true},
             %{name: "day", type: 3, required: true, choices: days},
             %{name: "every", type: 3, required: true, choices: every},
             %{name: "host", type: 6, required: false}
           ] = new.options

    assert hd(days) == %{name: "Monday", value: "1"}
    assert length(days) == 7
    assert Enum.map(every, & &1.value) == ~w(1w 2w 3w 4w 1st 2nd 3rd 4th last)
  end

  test "series edit picks the series and the first night, and leaves the rest optional" do
    group = Enum.find(command("tabletime").options, &(&1.name == "series"))
    edit = Enum.find(group.options, &(&1.name == "edit"))

    assert [
             %{name: "series", type: 3, required: true, autocomplete: true},
             %{name: "from", type: 3, required: false, autocomplete: true},
             %{name: "venue", type: 3, required: false, autocomplete: true},
             %{name: "day", type: 3, required: false},
             %{name: "every", type: 3, required: false},
             %{name: "host", type: 6, required: false, description: host}
           ] = edit.options

    # Left empty, editing keeps the host; only starting asks for a volunteer.
    assert host =~ "keep"
    refute host =~ "volunteer"
  end

  test "poll is a group with new, session, close and cancel" do
    group = Enum.find(command("tabletime").options, &(&1.name == "poll"))

    assert Enum.map(group.options, &{&1.type, &1.name}) == [
             {1, "new"},
             {1, "session"},
             {1, "close"},
             {1, "cancel"}
           ]

    [new, session, close, cancel] = group.options

    assert Enum.map(new.options, &{&1.name, &1.required}) ==
             [
               {"venue", true},
               {"title", true},
               {"days", true},
               {"time", true},
               {"closes", false},
               {"capacity", false},
               {"notes", false}
             ]

    assert Enum.map(session.options, &{&1.name, &1.required}) ==
             [{"session", true}, {"days", true}, {"closes", false}]

    assert [
             %{name: "session", autocomplete: true},
             %{name: "day", required: false, autocomplete: true}
           ] =
             close.options

    assert [%{name: "session", required: true, autocomplete: true}] = cancel.options
  end

  test "setup is only for Manage Server, and everything only for servers" do
    assert command("tabletime-setup").default_member_permissions == "32"
    refute Map.has_key?(command("tabletime"), :default_member_permissions)
    for command <- Commands.definitions(), do: assert(command.contexts == [0])
  end

  test "setup takes a text channel and a time zone with autocomplete" do
    assert [
             %{name: "channel", type: 7, required: true, channel_types: [0]},
             %{name: "timezone", type: 3, required: true, autocomplete: true}
           ] = command("tabletime-setup").options
  end

  test "the definitions hold only what Discord knows" do
    refute JSON.encode!(Commands.definitions()) =~ "intent"
  end

  test "paths resolve to intents" do
    assert Commands.resolve(["tabletime", "book"]) == {:ok, :book}
    assert Commands.resolve(["tabletime", "edit"]) == {:ok, :edit}
    assert Commands.resolve(["tabletime", "cancel"]) == {:ok, :cancel}
    assert Commands.resolve(["tabletime", "sessions"]) == {:ok, :list_sessions}
    assert Commands.resolve(["tabletime", "calendar"]) == {:ok, :calendar}
    assert Commands.resolve(["tabletime", "series", "list"]) == {:ok, :list_series}
    assert Commands.resolve(["tabletime", "series", "new"]) == {:ok, :new_series}
    assert Commands.resolve(["tabletime", "series", "edit"]) == {:ok, :edit_series}
    assert Commands.resolve(["tabletime", "series", "pause"]) == {:ok, :pause_series}
    assert Commands.resolve(["tabletime", "series", "resume"]) == {:ok, :resume_series}
    assert Commands.resolve(["tabletime", "series", "end"]) == {:ok, :end_series}
    assert Commands.resolve(["tabletime", "poll", "new"]) == {:ok, :new_poll}
    assert Commands.resolve(["tabletime", "poll", "session"]) == {:ok, :poll_session}
    assert Commands.resolve(["tabletime", "poll", "close"]) == {:ok, :close_poll}
    assert Commands.resolve(["tabletime", "poll", "cancel"]) == {:ok, :cancel_poll}
    assert Commands.resolve(["tabletime", "series"]) == :error
    assert Commands.resolve(["tabletime-setup"]) == {:ok, :setup}
    assert Commands.resolve(["tabletime", "nope"]) == :error
  end

  describe "register/2" do
    setup do
      stub_rest(fn :put, _, _ -> {200, []} end)
      :ok
    end

    test "globally" do
      assert :ok = Commands.register(:global, [])

      assert_received {:discord, :put, ["applications", _, "commands"], [_, _]}
      refute_received {:discord, _, _, _}
    end

    test "per server, clearing the global set so that nothing shows twice" do
      assert :ok = Commands.register(:guilds, [7, 8])

      assert_received {:discord, :put, ["applications", _, "commands"], []}
      assert_received {:discord, :put, ["applications", _, "guilds", "7", "commands"], [_, _]}
      assert_received {:discord, :put, ["applications", _, "guilds", "8", "commands"], [_, _]}
    end
  end

  test "a failed registration is logged" do
    stub_rest(fn _, _, _ -> {403, %{"code" => 50_001, "message" => "Missing Access"}} end)

    assert capture_log(fn -> Commands.register(:global, []) end) =~ "Missing Access"
  end
end
