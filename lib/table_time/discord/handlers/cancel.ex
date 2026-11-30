defmodule TableTime.Discord.Handlers.Cancel do
  @moduledoc "`/tabletime cancel`: asks before cancelling."

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Drafts
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{options: options}, %{guild: guild, actor: actor} = context) do
    case Booking.editable(options["session"], context) do
      {:ok, session} ->
        draft = %{intent: :cancel, session_id: session.id, fields: %{}}
        key = Drafts.put(actor.id, guild.id, draft)

        Response.message(question(session, guild),
          buttons: [{"Yes, cancel it", "confirm:#{key}"}, {"Keep it", "discard:#{key}"}]
        )

      {:refused, message} ->
        Response.message(message)
    end
  end

  defp question(session, guild) do
    question =
      "Cancel “#{session.title}” on <t:#{DateTime.to_unix(session.starts_at)}:F>? " <>
        "Everyone going will be told."

    if Scheduling.within_late_window?(session.starts_at, guild),
      do: question <> "\n\n" <> LateWarning.text(),
      else: question
  end
end
