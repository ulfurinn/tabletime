defmodule TableTime.Discord.Handlers.Book do
  @moduledoc """
  `/tabletime book`: books a session typed out in the command's options, or
  opens the booking form with what was typed when that isn't enough.
  """

  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Handlers.Suggestions

  @fields ~w(venue title start end capacity notes)
  @enough ~w(title start end)

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{options: options}, context) do
    draft = %{intent: :book, session_id: nil, fields: Map.take(options, @fields)}

    if Enum.all?(@enough, &is_map_key(options, &1)),
      do: Form.send_typed(draft, context),
      else: Form.open(draft, context)
  end
end
