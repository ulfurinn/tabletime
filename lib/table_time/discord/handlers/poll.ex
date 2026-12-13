defmodule TableTime.Discord.Handlers.Poll do
  @moduledoc """
  `/tabletime poll new | session | close | cancel`. They act at once and
  answer with a short confirmation; the poll itself is on the sessions channel.
  """

  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.PollInput
  alias TableTime.Discord.Response
  alias TableTimeWeb.PollFormat

  @new ~w(venue title days time closes capacity notes)

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{path: [_, _, "new"], options: options}, context),
    do: reply(PollInput.book(Map.take(options, @new), context), "Poll opened.")

  def handle(%{path: [_, _, "session"], options: options}, context) do
    fields = Map.take(options, ~w(days closes))
    reply(PollInput.open(options["session"], fields, context), "Poll opened.")
  end

  def handle(%{path: [_, _, "close"], options: options}, context) do
    case PollInput.close(options["session"], options["day"], context) do
      {:ok, {:decided, date}} -> Response.message("Decided on #{PollFormat.day(date)}.")
      {:ok, :cancelled} -> Response.message("No day was left, so the poll is cancelled.")
      other -> reply(other, nil)
    end
  end

  def handle(%{path: [_, _, "cancel"], options: options}, context),
    do: reply(PollInput.cancel(options["session"], context), "Poll cancelled.")

  defp reply({:ok, _}, done), do: Response.message(done)

  defp reply({status, message}, _done) when status in [:invalid, :refused],
    do: Response.message(message)
end
