defmodule TableTimeWeb.Links do
  @moduledoc """
  Absolute links that leave the app: in Discord messages, calendar events and
  people's calendar apps. The host always comes from the endpoint.

  The paths of the feeds are permanent: subscriptions keep them.
  """

  alias TableTimeWeb.Endpoint

  @type feed :: %{https: String.t(), webcal: String.t()}

  @doc "A server's page."
  @spec guild(map()) :: String.t()
  def guild(guild), do: Endpoint.url() <> "/g/#{guild.id}"

  @doc "A session's page."
  @spec session(map(), map()) :: String.t()
  def session(session, guild), do: guild(guild) <> "/sessions/#{session.id}"

  @doc "A series' page."
  @spec series(map(), map()) :: String.t()
  def series(series, guild), do: guild(guild) <> "/series/#{series.id}"

  @doc "The calendar feed of a server."
  @spec guild_feed(map()) :: feed()
  def guild_feed(guild), do: feed("/ics/g/#{guild.ics_token}.ics")

  @doc "The calendar feed of a user."
  @spec user_feed(map()) :: feed()
  def user_feed(user), do: feed("/ics/u/#{user.ics_token}.ics")

  # `webcal:` opens the calendar app; some calendars only take the plain link.
  defp feed(path) do
    url = Endpoint.url() <> path
    %{https: url, webcal: String.replace(url, ~r/\Ahttps?:/, "webcal:")}
  end
end
