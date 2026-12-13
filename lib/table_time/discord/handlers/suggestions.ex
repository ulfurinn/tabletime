defmodule TableTime.Discord.Handlers.Suggestions do
  @moduledoc """
  Autocomplete for the venue, session and series options, a poll's days, a series' nights,
  and how a typed start and end were read.
  """

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.PollInput
  alias TableTime.Discord.Response
  alias TableTime.Discord.SeriesInput
  alias TableTime.Discord.TimeInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence
  alias TableTimeWeb.PollFormat

  @max 25

  def handle(%{focused: {"venue", typed}}, context),
    do: Response.choices(venues(String.trim(typed || ""), context))

  # The poll commands pick among sessions by whether they have a poll.
  def handle(%{focused: {"session", typed}, path: [_, "poll", sub]}, context),
    do: Response.choices(sessions(String.downcase(typed || ""), context, poll: sub))

  def handle(%{focused: {"session", typed}}, context),
    do: Response.choices(sessions(String.downcase(typed || ""), context))

  def handle(%{focused: {"day", typed}, options: options, path: [_, "poll", "close"]}, context),
    do: Response.choices(days(options["session"], String.downcase(typed || ""), context))

  def handle(%{focused: {"series", typed}}, context),
    do: Response.choices(series(String.downcase(typed || ""), context))

  def handle(%{focused: {"from", typed}, options: options}, context),
    do: Response.choices(nights(options["series"], String.downcase(typed || ""), context))

  def handle(%{focused: {"start", typed}, options: options}, context) do
    {tz, _current} = times_of(options, context)
    Response.choices(start(String.trim(typed || ""), tz))
  end

  def handle(%{focused: {"end", typed}, options: options}, context) do
    {tz, current} = times_of(options, context)

    starts =
      case options["start"] do
        nil -> {:ok, current}
        typed -> TimeInput.parse_start(typed, tz)
      end

    case {String.trim(typed || ""), starts} do
      {"", _} -> Response.choices([])
      {typed, {:ok, %NaiveDateTime{} = starts}} -> Response.choices(ending(typed, starts, tz))
      _no_start -> Response.choices([])
    end
  end

  def handle(_interaction, _context), do: Response.choices([])

  # The time zone times are read in, and the start a typed end goes from: the
  # session's when changing one, else the server's and none.
  defp times_of(%{"session" => id}, context) when is_binary(id) do
    case Booking.editable(id, context) do
      {:ok, session} ->
        starts =
          session.starts_at |> DateTime.shift_zone!(session.timezone) |> DateTime.to_naive()

        {session.timezone, starts}

      {:refused, _} ->
        times_of(%{}, context)
    end
  end

  defp times_of(_options, %{guild: guild}), do: {guild.default_timezone, nil}

  # One choice: how it was read, sent back in a form that reads the same; or
  # why it couldn't be, sending what's typed as it is.
  defp start("", _tz), do: []

  defp start(typed, tz) do
    case TimeInput.parse_start(typed, tz) do
      {:ok, starts} -> [{long(starts), TimeInput.format_start(starts)}]
      {:error, message} -> [{message, typed}]
    end
  end

  defp ending(typed, starts, tz) do
    case TimeInput.parse_end(typed, starts, tz) do
      {:ok, ends} ->
        [{"#{long(ends)} · #{lasting(starts, ends, tz)}", TimeInput.format_end(ends, starts, tz)}]

      {:error, message} ->
        [{message, typed}]
    end
  end

  defp long(naive), do: Calendar.strftime(naive, "%a %-d %b %Y, %H:%M")

  # The time that passes, across clock changes too.
  defp lasting(starts, ends, tz) do
    minutes = DateTime.diff(instant(ends, tz), instant(starts, tz), :minute)

    case {div(minutes, 60), rem(minutes, 60)} do
      {0, m} -> "#{m}m"
      {h, 0} -> "#{h}h"
      {h, m} -> "#{h}h #{m}m"
    end
  end

  # As `TimeInput` reads a wall-clock time: one that happens twice is the first.
  defp instant(naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, time} -> time
      {:ambiguous, first, _second} -> first
      {:gap, _before, just_after} -> just_after
    end
  end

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

  # `poll: "session"` lists those a poll can be opened on, `"close"` and
  # `"cancel"` those it's open on.
  defp sessions(wanted, %{guild: guild, actor: actor} = context, opts \\ []) do
    context
    |> opts()
    |> Keyword.put(:load, [:day_pending?])
    |> Scheduling.list_upcoming_sessions!()
    |> Stream.filter(&String.contains?(String.downcase(&1.title), wanted))
    |> Stream.filter(&polled?(&1, opts[:poll]))
    |> Stream.filter(&Ash.can?({&1, :update}, actor, tenant: guild))
    |> Enum.take(@max)
    |> Enum.map(&{"#{when_(&1)} · #{&1.title}", &1.id})
  end

  defp polled?(_session, nil), do: true
  defp polled?(session, "session"), do: not session.day_pending?
  defp polled?(session, _open), do: session.day_pending?

  defp when_(%{day_pending?: true}), do: "day to be decided"
  defp when_(session), do: TableTimeWeb.TimeFormat.range(session, nil)

  # A poll's days that can still win, with their votes; the value is the
  # option's ID.
  defp days(session_id, wanted, context) do
    with {:ok, session} <- Booking.editable(session_id || "", context),
         {:ok, poll} <- PollInput.poll(session, context) do
      for option <- poll.options,
          not option.started?,
          label = PollFormat.day(option.date),
          String.contains?(String.downcase(label), wanted) do
        {"#{label} · #{PollFormat.votes(option.vote_count)}", option.id}
      end
    else
      _ -> []
    end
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
