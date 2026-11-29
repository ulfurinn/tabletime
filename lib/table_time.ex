defmodule TableTime do
  @moduledoc """
  TableTime keeps the contexts that define your domain
  and business logic.

  Contexts are also responsible for managing your data, regardless
  if it comes from the database, an external API or others.
  """

  @doc """
  Whether this node runs the Discord bot role: the gateway connection and the
  `discord` Oban queue. Set by `BOT_ENABLED` in `config/runtime.exs`.
  """
  def bot_enabled?, do: Application.get_env(:table_time, :bot_enabled?, false)
end
