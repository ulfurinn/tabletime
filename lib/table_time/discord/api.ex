defmodule TableTime.Discord.API do
  @moduledoc """
  The Discord REST calls, with Req.

  User calls take the user's OAuth access token; the rest use the bot token
  from `config :table_time, :discord`. Apart from the login, only the bot node
  makes bot calls, so one node sees all of its rate limits. They aren't
  retried here: their callers are Oban jobs, which know how.

  Extra Req options come from
  `config :table_time, TableTime.Discord.API, req_options: [...]`, which is
  how tests plug in `Req.Test` stubs.
  """

  alias TableTime.Discord.Error

  @base_url "https://discord.com/api/v10"
  @page_size 100

  @type guild :: %{required(String.t()) => term()}
  @type result :: {:ok, term()} | {:error, Error.t()}

  @doc "The guilds the user is in, with their `permissions` bitfield and `owner` flag."
  @spec current_user_guilds(String.t()) :: {:ok, [guild()]} | {:error, Error.t()}
  def current_user_guilds(access_token) do
    get("/users/@me/guilds", bearer(access_token), params: [limit: 200], retry: :transient)
  end

  @doc "The user's member object in one guild: `nick` and `roles`."
  @spec current_user_member(String.t(), integer()) :: result()
  def current_user_member(access_token, guild_discord_id) do
    get("/users/@me/guilds/#{guild_discord_id}/member", bearer(access_token), retry: :transient)
  end

  @doc "The guilds the bot is in."
  @spec bot_guilds() :: {:ok, [guild()]} | {:error, Error.t()}
  def bot_guilds do
    get("/users/@me/guilds", bot(), params: [limit: 200], retry: :transient)
  end

  @doc "A guild, with its `roles` and `owner_id`."
  @spec guild(integer()) :: result()
  def guild(guild_id), do: get("/guilds/#{guild_id}", bot())

  @doc "A member of a guild."
  @spec member(integer(), integer()) :: result()
  def member(guild_id, user_id), do: get("/guilds/#{guild_id}/members/#{user_id}", bot())

  @spec create_event(integer(), map()) :: result()
  def create_event(guild_id, event), do: post("/guilds/#{guild_id}/scheduled-events", event)

  @spec update_event(integer(), integer(), map()) :: result()
  def update_event(guild_id, event_id, event),
    do: request(:patch, "/guilds/#{guild_id}/scheduled-events/#{event_id}", bot(), json: event)

  @spec get_event(integer(), integer()) :: result()
  def get_event(guild_id, event_id),
    do: get("/guilds/#{guild_id}/scheduled-events/#{event_id}", bot())

  @doc "The server's scheduled events that haven't ended."
  @spec list_events(integer()) :: {:ok, [map()]} | {:error, Error.t()}
  def list_events(guild_id), do: get("/guilds/#{guild_id}/scheduled-events", bot())

  @doc "Everyone interested in an event, as `user` and, if they're in the guild, `member`."
  @spec event_users(integer(), integer()) :: {:ok, [map()]} | {:error, Error.t()}
  def event_users(guild_id, event_id),
    do: event_users_after("/guilds/#{guild_id}/scheduled-events/#{event_id}/users", nil, [])

  @spec create_message(integer(), map()) :: result()
  def create_message(channel_id, message), do: post("/channels/#{channel_id}/messages", message)

  @spec update_message(integer(), integer(), map()) :: result()
  def update_message(channel_id, message_id, message),
    do: request(:patch, "/channels/#{channel_id}/messages/#{message_id}", bot(), json: message)

  @spec delete_message(integer(), integer()) :: result()
  def delete_message(channel_id, message_id),
    do: request(:delete, "/channels/#{channel_id}/messages/#{message_id}", bot(), [])

  @doc "Starts the thread on a message. Its ID is the message's."
  @spec start_thread(integer(), integer(), String.t()) :: result()
  def start_thread(channel_id, message_id, name),
    do: post("/channels/#{channel_id}/messages/#{message_id}/threads", %{name: name})

  @doc "Replaces all of the application's global commands."
  @spec put_global_commands([map()]) :: result()
  def put_global_commands(commands),
    do: request(:put, "/applications/#{application_id()}/commands", bot(), json: commands)

  @doc "Replaces all of the application's commands in one guild."
  @spec put_guild_commands(integer(), [map()]) :: result()
  def put_guild_commands(guild_id, commands) do
    path = "/applications/#{application_id()}/guilds/#{guild_id}/commands"
    request(:put, path, bot(), json: commands)
  end

  @doc "Answers an interaction."
  @spec respond(integer(), String.t(), map()) :: result()
  def respond(interaction_id, token, response),
    do: post("/interactions/#{interaction_id}/#{token}/callback", response)

  defp event_users_after(path, after_id, acc) do
    params =
      [limit: @page_size, with_member: true] ++ if(after_id, do: [after: after_id], else: [])

    case get(path, bot(), params: params) do
      {:ok, page} when length(page) == @page_size ->
        event_users_after(path, List.last(page)["user"]["id"], acc ++ page)

      {:ok, page} ->
        {:ok, acc ++ page}

      {:error, error} ->
        {:error, error}
    end
  end

  defp get(path, auth, opts \\ []), do: request(:get, path, auth, opts)
  defp post(path, body), do: request(:post, path, bot(), json: body)

  defp request(method, path, auth, opts) do
    [
      method: method,
      base_url: @base_url,
      url: path,
      headers: [authorization: auth],
      retry: false
    ]
    |> Keyword.merge(opts)
    |> Keyword.merge(req_options())
    |> Req.request()
    |> case do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, response} -> {:error, Error.from_response(response)}
      {:error, exception} -> {:error, Error.from_exception(exception)}
    end
  end

  defp bearer(token), do: "Bearer #{token}"

  defp bot do
    token = discord_config(:token) || raise "the Discord bot token (DISCORD_TOKEN) is not set"
    "Bot #{token}"
  end

  defp application_id do
    discord_config(:client_id) || raise "DISCORD_CLIENT_ID is not set"
  end

  defp discord_config(key), do: Application.get_env(:table_time, :discord, [])[key]

  defp req_options do
    Application.get_env(:table_time, __MODULE__, [])[:req_options] || []
  end
end
