defmodule TableTime.Discord.APITest do
  use ExUnit.Case, async: true

  import TableTime.DiscordStub

  alias TableTime.Discord.API
  alias TableTime.Discord.Error

  test "calls are made as the bot and return the body" do
    stub_rest(fn :post, ["guilds", "1", "scheduled-events"], %{"name" => "Night"} ->
      {200, %{"id" => "5"}}
    end)

    assert {:ok, %{"id" => "5"}} = API.create_event(1, %{name: "Night"})
    assert_received {:discord, :post, ["guilds", "1", "scheduled-events"], %{"name" => "Night"}}
    assert_received {:discord_authorization, "Bot test-bot-token"}
  end

  test "a rate limit is worth retrying, after the time Discord asks for" do
    stub_rest(fn _, _, _ -> {429, %{"retry_after" => 1.5, "code" => 0}} end)

    assert {:error, %Error{kind: :retry, status: 429, retry_after: 2}} =
             API.update_event(1, 2, %{name: "Night"})
  end

  test "server and connection errors are worth retrying" do
    stub_rest(fn _, _, _ -> {503, %{}} end)
    assert {:error, %Error{kind: :retry, status: 503}} = API.create_message(1, %{})

    Req.Test.stub(API, &Req.Test.transport_error(&1, :timeout))
    assert {:error, %Error{kind: :retry, status: nil}} = API.create_message(1, %{})
  end

  test "a missing object is gone" do
    stub_rest(fn _, _, _ -> {404, %{"code" => 10_008}} end)
    assert {:error, %Error{kind: :gone, code: 10_008}} = API.update_message(1, 2, %{})
  end

  test "a refusal is permanent and keeps Discord's code" do
    stub_rest(fn _, _, _ -> {403, %{"code" => 50_013, "message" => "Missing Permissions"}} end)

    assert {:error, %Error{kind: :permanent, code: 50_013} = error} = API.create_message(1, %{})
    assert Exception.message(error) =~ "Missing Permissions"
  end

  describe "event_users/2" do
    test "joins the pages" do
      first = for id <- 1..100, do: %{"user" => %{"id" => "#{id}"}}
      second = [%{"user" => %{"id" => "101"}}]

      stub_rest(fn :get, ["guilds", "1", "scheduled-events", "2", "users"], params ->
        assert params["with_member"] == "true"
        if params["after"] == "100", do: {200, second}, else: {200, first}
      end)

      assert {:ok, users} = API.event_users(1, 2)
      assert length(users) == 101
    end

    test "is an error, not a partial list, when a later page fails" do
      first = for id <- 1..100, do: %{"user" => %{"id" => "#{id}"}}

      stub_rest(fn _, _, params ->
        if params["after"], do: {500, %{}}, else: {200, first}
      end)

      assert {:error, %Error{kind: :retry}} = API.event_users(1, 2)
    end
  end

  test "commands are registered for the application" do
    stub_rest(fn :put, path, _ -> {200, path} end)

    assert {:ok, ["applications", "test-client-id", "commands"]} = API.put_global_commands([])

    assert {:ok, ["applications", "test-client-id", "guilds", "7", "commands"]} =
             API.put_guild_commands(7, [])
  end

  test "an interaction is answered with its token" do
    stub_rest(fn :post, ["interactions", "1", "tok", "callback"], %{"type" => 4} ->
      {204, nil}
    end)

    assert {:ok, _} = API.respond(1, "tok", %{type: 4})
  end

  test "an event, the server's events, and deleting a message" do
    stub_rest(fn
      :get, ["guilds", "1", "scheduled-events", "2"], _ -> {200, %{"id" => "2"}}
      :get, ["guilds", "1", "scheduled-events"], _ -> {200, [%{"id" => "2"}]}
      :delete, ["channels", "3", "messages", "4"], _ -> {204, nil}
    end)

    assert {:ok, %{"id" => "2"}} = API.get_event(1, 2)
    assert_received {:discord, :get, ["guilds", "1", "scheduled-events", "2"], _}

    assert {:ok, [%{"id" => "2"}]} = API.list_events(1)
    assert_received {:discord, :get, ["guilds", "1", "scheduled-events"], _}

    assert {:ok, _} = API.delete_message(3, 4)
    assert_received {:discord, :delete, ["channels", "3", "messages", "4"], _}
  end
end
