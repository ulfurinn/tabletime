defmodule TableTime.Discord.API do
  @moduledoc """
  The few Discord REST calls the web app makes itself, with Req.

  User calls take the user's OAuth access token; bot calls use the bot token
  from `config :table_time, :discord`. Extra Req options come from
  `config :table_time, TableTime.Discord.API, req_options: [...]`, which is
  how tests plug in `Req.Test` stubs.
  """

  @base_url "https://discord.com/api/v10"

  @type guild :: %{required(String.t()) => term()}

  @doc "The guilds the user is in, with their `permissions` bitfield and `owner` flag."
  @spec current_user_guilds(String.t()) :: {:ok, [guild()]} | {:error, term()}
  def current_user_guilds(access_token) do
    get("/users/@me/guilds", bearer(access_token), params: [limit: 200])
  end

  @doc "The user's member object in one guild: `nick` and `roles`."
  @spec current_user_member(String.t(), integer()) :: {:ok, map()} | {:error, term()}
  def current_user_member(access_token, guild_discord_id) do
    get("/users/@me/guilds/#{guild_discord_id}/member", bearer(access_token))
  end

  @doc "The guilds the bot is in."
  @spec bot_guilds() :: {:ok, [guild()]} | {:error, term()}
  def bot_guilds do
    get("/users/@me/guilds", bot(), params: [limit: 200])
  end

  defp get(path, auth, opts \\ []) do
    [base_url: @base_url, url: path, headers: [authorization: auth], retry: :transient]
    |> Keyword.merge(opts)
    |> Keyword.merge(req_options())
    |> Req.get()
    |> case do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp bearer(token), do: "Bearer #{token}"

  defp bot do
    token =
      Application.get_env(:table_time, :discord, [])[:token] ||
        raise "the Discord bot token (DISCORD_TOKEN) is not set"

    "Bot #{token}"
  end

  defp req_options do
    Application.get_env(:table_time, __MODULE__, [])[:req_options] || []
  end
end
