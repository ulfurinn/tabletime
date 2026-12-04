defmodule TableTime.Discord.Handlers.Series do
  @moduledoc """
  `/tabletime series list | pause | resume | end`. Pausing and resuming act
  at once; ending asks first, through the same confirm and discard buttons as
  cancelling a session.
  """

  alias TableTime.Discord.Drafts
  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence

  @not_found "Couldn't find that series. Pick one from the list."
  @shown 15

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{path: [_, _, "list"]}, context), do: list(context)

  def handle(%{path: [_, _, "pause"], options: options}, context) do
    with_series(options["series"], :pause, context, fn
      %{status: :active} = series ->
        act(&Scheduling.pause_series/2, series, context, "Paused “#{name(series)}”.")

      series ->
        Response.message("“#{name(series)}” isn't running.")
    end)
  end

  def handle(%{path: [_, _, "resume"], options: options}, context) do
    with_series(options["series"], :resume, context, fn
      %{status: :paused} = series ->
        act(&Scheduling.resume_series/2, series, context, "Resumed “#{name(series)}”.")

      series ->
        Response.message("“#{name(series)}” isn't paused.")
    end)
  end

  def handle(%{path: [_, _, "end"], options: options}, %{guild: guild, actor: actor} = context) do
    with_series(options["series"], :end_series, context, fn
      %{status: :ended} = series ->
        Response.message("“#{name(series)}” has ended already.")

      series ->
        key = Drafts.put(actor.id, guild.id, %{intent: :end_series, series_id: series.id})

        Response.message(
          "End “#{name(series)}”? Its upcoming nights are cancelled, and everyone going is told.",
          buttons: [{"Yes, end it", "confirm:#{key}"}, {"Keep it", "discard:#{key}"}]
        )
    end)
  end

  @doc "Ends a series, after the question; for `Handlers.Form`."
  @spec end_series(String.t(), map()) :: {:ok, String.t()} | {:refused, String.t()}
  def end_series(series_id, context) do
    with {:ok, series} <- find(series_id, :end_series, context) do
      case Scheduling.end_series(series, opts(context)) do
        {:ok, series} -> {:ok, "Ended “#{name(series)}”."}
        {:error, error} -> {:refused, ErrorText.from(error)}
      end
    end
  end

  defp with_series(id, action, context, fun) do
    case find(id, action, context) do
      {:ok, series} -> fun.(series)
      {:refused, message} -> Response.message(message)
    end
  end

  defp find(id, action, %{guild: guild, actor: actor} = context) do
    with {:ok, _} <- Ash.Type.cast_input(:uuid, id),
         {:ok, series} <- Scheduling.get_series(id, opts(context)) do
      if Ash.can?({series, action}, actor, tenant: guild),
        do: {:ok, series},
        else: {:refused, "You're not allowed to do that."}
    else
      _ -> {:refused, @not_found}
    end
  end

  defp act(fun, series, context, done) do
    case fun.(series, opts(context)) do
      {:ok, _} -> Response.message(done)
      {:error, error} -> Response.message(ErrorText.from(error))
    end
  end

  defp list(context) do
    series =
      context
      |> opts()
      |> Keyword.put(:load, [:next_night_at])
      |> Scheduling.list_series!()
      |> Enum.filter(&(&1.status in [:active, :paused]))

    case series do
      [] ->
        Response.message("No series yet. Start one on the web.")

      series ->
        lines = series |> Enum.take(@shown) |> Enum.map(&line/1)

        rest =
          case length(series) - @shown do
            more when more > 0 -> ["… and #{more} more on the web"]
            _ -> []
          end

        Response.message(Enum.join(lines ++ rest, "\n"))
    end
  end

  defp line(series) do
    next =
      case {series.status, series.next_night_at} do
        {:paused, _} -> "paused"
        {_, nil} -> "no nights booked"
        {_, at} -> "next <t:#{DateTime.to_unix(at)}:F>"
      end

    "#{name(series)} · #{Recurrence.describe(series.recurrence)} · #{next}"
  end

  defp name(series), do: Payloads.truncate(series.title, 80)

  defp opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
