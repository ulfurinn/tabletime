defmodule TableTime.Discord.Consumer do
  @moduledoc """
  Receives Discord gateway events. This is the only module that knows
  Nostrum's structs: it turns each event into plain data and hands it on.

  Nostrum runs every event in its own task, so events can be handled out of
  order.
  """

  @behaviour Nostrum.Consumer

  @impl true
  def handle_event(_event), do: :ok
end
