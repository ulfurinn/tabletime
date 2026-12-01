defmodule TableTime.Discord.Handlers.Edit do
  @moduledoc "`/tabletime edit`: opens the form with the session in it."

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Response
  alias TableTime.Discord.TimeInput

  # What a form's text input can hold.
  @max_notes 4000

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{options: options}, context) do
    case Booking.editable(options["session"], context) do
      {:ok, session} ->
        fields = Map.merge(fields(session), Map.take(options, ["venue"]))
        Form.open(%{intent: :edit, session_id: session.id, fields: fields}, context)

      {:refused, message} ->
        Response.message(message)
    end
  end

  defp fields(session) do
    starts = local(session.starts_at, session.timezone)

    fields = %{
      "title" => session.title,
      "start" => TimeInput.format_start(starts),
      "end" =>
        session.ends_at
        |> local(session.timezone)
        |> TimeInput.format_end(starts, session.timezone),
      "capacity" => if(session.capacity, do: to_string(session.capacity), else: "")
    }

    # Notes that don't fit are left out, and so left alone.
    notes = session.description || ""
    if String.length(notes) <= @max_notes, do: Map.put(fields, "notes", notes), else: fields
  end

  defp local(utc, tz), do: utc |> DateTime.shift_zone!(tz) |> DateTime.to_naive()
end
