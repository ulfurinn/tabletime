defmodule TableTime.Discord.Handlers.Edit do
  @moduledoc """
  `/tabletime edit`: changes what's typed out in the command's options at
  once, or, with nothing typed, opens the form with the session in it.
  """

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Response
  alias TableTime.Discord.TimeInput

  @fields ~w(venue title start end capacity notes)

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{options: options}, context) do
    case Booking.editable(options["session"], context) do
      {:ok, session} ->
        current = fields(session)
        typed = Map.take(options, @fields)
        draft = %{intent: :edit, session_id: session.id, fields: Map.merge(current, typed)}

        # Typed out, it's as if the form had been sent with just that changed.
        if typed == %{},
          do: Form.open(draft, context),
          else: Form.send_typed(Map.put(draft, :prefilled, current), context)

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
