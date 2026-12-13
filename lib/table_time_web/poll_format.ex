defmodule TableTimeWeb.PollFormat do
  @moduledoc """
  How a poll's days and votes read, alike on the web and on Discord.
  """

  @doc "A poll's day, e.g. \"Tue 16 Dec\"."
  @spec day(Date.t()) :: String.t()
  def day(date), do: Calendar.strftime(date, "%a %-d %b")

  @doc "A day's vote count, e.g. \"1 vote\" or \"3 votes\"."
  @spec votes(non_neg_integer()) :: String.t()
  def votes(1), do: "1 vote"
  def votes(count), do: "#{count} votes"
end
