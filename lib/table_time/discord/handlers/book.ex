defmodule TableTime.Discord.Handlers.Book do
  @moduledoc "`/tabletime book`: opens the booking form."

  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Handlers.Suggestions

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{options: options}, context) do
    Form.open(%{intent: :book, session_id: nil, fields: %{"venue" => options["venue"]}}, context)
  end
end
