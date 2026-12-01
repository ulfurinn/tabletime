defmodule TableTime.Discord.Handlers.Edit do
  @moduledoc "`/tabletime edit`: opens the form with the session in it."

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Response
  alias TableTime.Discord.TimeInput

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

    # What doesn't fit is left out, and so left alone.
    Form.fitting(%{
      "title" => session.title,
      "start" => TimeInput.format_start(starts),
      "end" =>
        session.ends_at
        |> local(session.timezone)
        |> TimeInput.format_end(starts, session.timezone),
      "capacity" => if(session.capacity, do: to_string(session.capacity), else: ""),
      "notes" => session.description || ""
    })
  end

  defp local(utc, tz), do: utc |> DateTime.shift_zone!(tz) |> DateTime.to_naive()
end
