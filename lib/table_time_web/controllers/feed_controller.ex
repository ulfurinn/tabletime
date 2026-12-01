defmodule TableTimeWeb.FeedController do
  @moduledoc """
  Serves the calendar feeds. The token in the path is the only key, so
  nothing here needs a session.

  Clients poll, so an unchanged feed is answered with a 304. That goes by
  `ETag` alone: a session that drops out of a feed doesn't make any date in
  it newer, so `Last-Modified` would hide that.
  """

  use TableTimeWeb, :controller

  alias TableTime.Feeds

  def guild(conn, %{"file" => file}) do
    serve(conn, with({:ok, token} <- token(file), do: Feeds.guild(token)))
  end

  def user(conn, %{"file" => file} = params) do
    opts = %{guild: guild_filter(params["guild"]), interested?: params["interested"] == "1"}
    serve(conn, with({:ok, token} <- token(file), do: Feeds.user(token, opts)))
  end

  defp token(file) do
    case String.split(file, ".ics") do
      [token, ""] -> {:ok, token}
      _ -> :error
    end
  end

  # Anything that isn't a server's ID matches none.
  defp guild_filter(none) when none in [nil, ""], do: nil
  defp guild_filter(id) when is_binary(id), do: id
  defp guild_filter(_nonsense), do: "none"

  defp serve(conn, :error), do: send_resp(conn, 404, "Not found")

  defp serve(conn, {:ok, body}) do
    etag = ~s("#{:sha256 |> :crypto.hash(body) |> Base.encode16(case: :lower)}")

    conn =
      conn
      |> put_resp_header("etag", etag)
      |> put_resp_header("cache-control", "private, no-cache")

    if fresh?(conn, etag) do
      send_resp(conn, 304, "")
    else
      conn |> put_resp_content_type("text/calendar") |> send_resp(200, body)
    end
  end

  # Proxies that compress make the tag a weak one.
  defp fresh?(conn, etag) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&(&1 |> String.trim() |> String.replace_prefix("W/", "")))
    |> Enum.any?(&(&1 in [etag, "*"]))
  end
end
