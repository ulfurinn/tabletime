defmodule TableTimeWeb.PollFormat do
  @moduledoc """
  How a poll's days read, alike on the web and on Discord.
  """

  @doc "A poll's day, e.g. \"Tue 16 Dec\"."
  @spec day(Date.t()) :: String.t()
  def day(date), do: Calendar.strftime(date, "%a %-d %b")
end
