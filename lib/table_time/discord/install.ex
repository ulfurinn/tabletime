defmodule TableTime.Discord.Install do
  @moduledoc """
  The link that adds the bot to a server.

  In prod the scopes and permissions come from the application's default
  install settings in the Developer Portal. Elsewhere the application may not
  have any, so the link spells them out.
  """

  alias TableTime.Discord.Permissions

  @settings Application.compile_env(:table_time, :install_settings, :default)

  @doc "The link for the configured application, if there is one."
  @spec url() :: String.t() | nil
  def url, do: url(Application.get_env(:table_time, :discord, [])[:client_id], @settings)

  @doc "The link for an application, with its `:default` settings or `:explicit` ones."
  @spec url(String.t() | nil, :default | :explicit) :: String.t() | nil
  def url(client_id, _settings) when client_id in [nil, ""], do: nil

  def url(client_id, settings) do
    query = URI.encode_query([{:client_id, client_id} | params(settings)])
    "https://discord.com/oauth2/authorize?" <> query
  end

  defp params(:default), do: []

  defp params(:explicit),
    do: [scope: "bot applications.commands", permissions: Permissions.bot()]
end
