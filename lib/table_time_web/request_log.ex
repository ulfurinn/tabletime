defmodule TableTimeWeb.RequestLog do
  @moduledoc "At which level the endpoint logs a request."

  @doc "The paths of the calendar feeds are secrets, so they aren't logged."
  @spec level(Plug.Conn.t()) :: Logger.level() | false
  def level(%{path_info: ["ics" | _]}), do: false
  def level(_conn), do: :info
end
