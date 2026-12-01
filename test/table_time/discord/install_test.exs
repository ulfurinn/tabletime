defmodule TableTime.Discord.InstallTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.Install

  defp query(url), do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

  test "with the application's own settings, the link has only its ID" do
    assert Install.url("123", :default) == "https://discord.com/oauth2/authorize?client_id=123"
  end

  test "otherwise it has the scopes and the permissions" do
    url = Install.url("123", :explicit)
    assert String.starts_with?(url, "https://discord.com/oauth2/authorize?")

    assert query(url) == %{
             "client_id" => "123",
             "scope" => "bot applications.commands",
             # View Channels, Send Messages, Embed Links, Create Public
             # Threads, Send Messages in Threads, Create Events.
             "permissions" => "17901423709184"
           }
  end

  test "without an application there's no link" do
    for id <- [nil, ""],
        settings <- [:default, :explicit],
        do: assert(Install.url(id, settings) == nil)
  end

  test "the app's own link is the configured application's" do
    assert query(Install.url())["client_id"] == "test-client-id"
  end

  test "only dev spells the settings out" do
    for {env, settings} <- [dev: :explicit, prod: nil] do
      config = Config.Reader.read!("config/#{env}.exs", env: env)
      assert config[:table_time][:install_settings] == settings
    end
  end
end
