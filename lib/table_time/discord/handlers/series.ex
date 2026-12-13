defmodule TableTime.Discord.Handlers.Series do
  @moduledoc """
  `/tabletime series list | new | edit | pause | resume | end`. Starting
  and changing one open a form, like booking. Pausing and resuming act at once; ending asks first,
  through the same confirm and discard buttons as cancelling a session.
  """

  alias TableTime.Discord.Drafts
  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Handlers.Form
  alias TableTime.Discord.Identity
  alias TableTime.Discord.Handlers.Suggestions
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Discord.SeriesInput
  alias TableTime.Discord.TimeInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence
  alias TableTimeWeb.Links

  @not_found "Couldn't find that series. Pick one from the list."
  # A line is up to about 230 characters, and a message holds 2000.
  @shown 8

  def handle(%{kind: :autocomplete} = interaction, context),
    do: Suggestions.handle(interaction, context)

  def handle(%{path: [_, _, "list"]}, context), do: list(context)

  def handle(%{path: [_, _, "new"], options: options} = interaction, context) do
    case host(options["host"], interaction, context) do
      {:ok, host} ->
        fields = options |> Map.take(["venue", "day", "every"]) |> Map.merge(host)
        Form.open(%{intent: :new_series, fields: fields}, context)

      {:refused, message} ->
        Response.message(message)
    end
  end

  def handle(%{path: [_, _, "edit"], options: options} = interaction, context) do
    with {:ok, series} <- SeriesInput.editable(options["series"], context),
         {:ok, from} <- from(series, options["from"], context),
         {:ok, host} <- host(options["host"], interaction, context) do
      fields =
        series
        |> current()
        |> Form.fitting(:edit_series)
        |> Map.merge(Map.take(options, ["venue", "day", "every"]))
        |> Map.merge(host)
        |> Map.put("from", from)

      Form.open(%{intent: :edit_series, series_id: series.id, fields: fields}, context)
    else
      {:refused, message} -> Response.message(message)
    end
  end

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

  # The first night to change: one of its upcoming nights, the next by default.
  defp from(series, picked, %{guild: guild}) do
    dates = SeriesInput.upcoming_dates(series, guild)

    cond do
      picked in [nil, ""] -> {:ok, List.first(dates) || today(series.timezone)}
      picked in dates -> {:ok, picked}
      true -> {:refused, "Pick a date from the list."}
    end
  end

  defp today(tz), do: tz |> DateTime.now!() |> DateTime.to_date() |> Date.to_iso8601()

  # What the form starts with.
  defp current(series) do
    ends = Time.add(series.start_time, series.duration_minutes, :minute)

    %{
      "title" => series.title,
      "time" => TimeInput.format_time_range(series.start_time, ends),
      "last" => if(series.ends_on, do: TimeInput.format_date(series.ends_on), else: ""),
      "capacity" => if(series.capacity, do: to_string(series.capacity), else: ""),
      "notes" => series.description || ""
    }
  end

  # The member picked comes with the interaction; they may be new to Table
  # Time. Someone who isn't in the server, or a bot, doesn't.
  defp host(nil, _interaction, _context), do: {:ok, %{}}

  defp host(discord_id, interaction, %{guild: guild}) do
    case interaction.users[discord_id] do
      nil -> {:refused, "Pick someone from this server."}
      member -> {:ok, %{"host" => Identity.actor(guild, member).id}}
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

  defp list(%{guild: guild} = context) do
    series =
      context
      |> opts()
      |> Keyword.put(:load, [:next_night_at])
      |> Scheduling.list_series!()
      |> Enum.filter(&(&1.status in [:active, :paused]))

    case series do
      [] ->
        Response.message("No series yet. Start one with /tabletime series new.")

      series ->
        lines = series |> Enum.take(@shown) |> Enum.map(&line(&1, guild))

        rest =
          case length(series) - @shown do
            more when more > 0 -> ["… and [#{more} more](<#{Links.guild(guild)}/series>)"]
            _ -> []
          end

        Response.message(Enum.join(lines ++ rest, "\n"))
    end
  end

  defp line(series, guild) do
    next =
      case {series.status, series.next_night_at} do
        {:paused, _} -> "paused"
        {_, nil} -> "no nights booked"
        {_, at} -> "next <t:#{DateTime.to_unix(at)}:F>"
      end

    # Discord has no way to escape brackets in a link's text.
    title = series |> name() |> String.replace("[", "(") |> String.replace("]", ")")

    "[#{title}](<#{Links.series(series, guild)}>) · " <>
      "#{Recurrence.describe(series.recurrence)} · #{next}"
  end

  defp name(series), do: Payloads.truncate(series.title, 80)

  defp opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
