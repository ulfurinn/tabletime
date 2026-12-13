defmodule TableTime.Discord.Handlers.Suggestions do
  @moduledoc "Autocomplete for the venue, session and series options, and a series' nights."

  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Discord.SeriesInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence

  @max 25

  def handle(%{focused: {"venue", typed}}, context),
    do: Response.choices(venues(String.trim(typed || ""), context))

  def handle(%{focused: {"session", typed}}, context),
    do: Response.choices(sessions(String.downcase(typed || ""), context))

  def handle(%{focused: {"series", typed}}, context),
    do: Response.choices(series(String.downcase(typed || ""), context))

  def handle(%{focused: {"from", typed}, options: options}, context),
    do: Response.choices(nights(options["series"], String.downcase(typed || ""), context))

  def handle(_interaction, _context), do: Response.choices([])

  defp venues(typed, context) do
    wanted = String.downcase(typed)

    venues =
      [query: [sort: [name: :asc]]]
      |> Keyword.merge(opts(context))
      |> Scheduling.list_venues!()
      |> Enum.filter(&String.contains?(String.downcase(&1.name), wanted))

    known? = typed == "" or Enum.any?(venues, &(String.downcase(&1.name) == wanted))
    existing = for venue <- venues, do: {venue.name, "id:#{venue.id}"}

    if known?, do: existing, else: Enum.take(existing, @max - 1) ++ [addition(typed)]
  end

  defp addition(typed) do
    name = Payloads.truncate(typed, 90)
    {"Add “#{name}”", name}
  end

  defp sessions(wanted, %{guild: guild, actor: actor} = context) do
    context
    |> opts()
    |> Scheduling.list_upcoming_sessions!()
    |> Stream.filter(&String.contains?(String.downcase(&1.title), wanted))
    |> Stream.filter(&Ash.can?({&1, :update}, actor, tenant: guild))
    |> Enum.take(@max)
    |> Enum.map(&{"#{TableTimeWeb.TimeFormat.range(&1, nil)} · #{&1.title}", &1.id})
  end

  defp series(wanted, %{guild: guild, actor: actor} = context) do
    context
    |> opts()
    |> Scheduling.list_series!()
    |> Stream.filter(&(&1.status != :ended))
    |> Stream.filter(&String.contains?(String.downcase(&1.title), wanted))
    |> Stream.filter(&Ash.can?({&1, :update}, actor, tenant: guild))
    |> Enum.take(@max)
    |> Enum.map(
      &{Payloads.truncate("#{&1.title} · #{Recurrence.describe(&1.recurrence)}", 100), &1.id}
    )
  end

  # The dates of the series' upcoming nights, for "from".
  defp nights(series_id, wanted, %{guild: guild} = context) do
    case SeriesInput.editable(series_id || "", context) do
      {:ok, series} ->
        for date <- SeriesInput.upcoming_dates(series, guild),
            label = Calendar.strftime(Date.from_iso8601!(date), "%a %-d %b"),
            String.contains?(String.downcase(label), wanted) or String.contains?(date, wanted),
            do: {label, date}

      {:refused, _} ->
        []
    end
  end

  defp opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
