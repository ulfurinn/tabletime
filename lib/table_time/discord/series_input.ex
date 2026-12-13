defmodule TableTime.Discord.SeriesInput do
  @moduledoc """
  Starts or changes a series from what people picked and typed in Discord,
  like `TableTime.Discord.Booking` does for sessions. `fields` is a plain map
  of strings:

    * `"venue"`: `"id:<venue id>"`, or a name, which is added if it's new
    * `"day"`: `"1"` (Monday) to `"7"` (Sunday)
    * `"every"`: `"1w"` to `"4w"` (weeks), or `"1st"` to `"4th"` or `"last"`
      (that weekday of the month)
    * `"host"`: a user ID
    * `"title"`, `"time"` (`19:00–23:00`), `"capacity"`, `"notes"`
    * `"first"`: the first night, when starting; empty for today on
    * `"last"`: the last night, when changing; empty for no end
    * `"from"`: an ISO date, when changing: the first night the change is for

  A field that isn't there is left alone; an empty one is cleared. The time
  zone and planned games are never changed from here.
  """

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.TimeInput
  alias TableTime.Discord.VenueInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Series
  alias TableTime.Scheduling.Series.Propagation
  alias TableTime.Scheduling.Session

  @type context :: %{:guild => map(), :actor => map(), optional(atom()) => term()}
  @type result ::
          {:ok, Series.t()}
          | {:confirm, {:late, [Session.t()]}}
          | {:invalid, String.t()}
          | {:refused, String.t()}

  @not_found "Couldn't find that series. Pick one from the list."

  @every %{
    "1w" => %{frequency: :weekly, interval: 1, nth: nil},
    "2w" => %{frequency: :weekly, interval: 2, nth: nil},
    "3w" => %{frequency: :weekly, interval: 3, nth: nil},
    "4w" => %{frequency: :weekly, interval: 4, nth: nil},
    "1st" => %{frequency: :monthly_nth_weekday, nth: 1},
    "2nd" => %{frequency: :monthly_nth_weekday, nth: 2},
    "3rd" => %{frequency: :monthly_nth_weekday, nth: 3},
    "4th" => %{frequency: :monthly_nth_weekday, nth: 4},
    "last" => %{frequency: :monthly_nth_weekday, nth: -1}
  }

  @doc "The `every` choices, in order, as `{label, value}`."
  @spec every_choices() :: [{String.t(), String.t()}]
  def every_choices do
    [
      {"Every week", "1w"},
      {"Every 2 weeks", "2w"},
      {"Every 3 weeks", "3w"},
      {"Every 4 weeks", "4w"},
      {"1st of the month", "1st"},
      {"2nd of the month", "2nd"},
      {"3rd of the month", "3rd"},
      {"4th of the month", "4th"},
      {"Last of the month", "last"}
    ]
  end

  @doc "Starts a series."
  @spec create(map(), context()) :: result()
  def create(fields, %{guild: guild} = context) do
    tz = guild.default_timezone

    with {:ok, rule} <- new_rule(fields),
         {:ok, params} <- params(fields, tz),
         {:ok, starts_on} <- first(fields["first"], tz),
         {:ok, venue} <- VenueInput.resolve(fields["venue"] || "", context) do
      params = Map.merge(params, %{recurrence: rule, starts_on: starts_on})

      VenueInput.save(venue, context, fn venue_id ->
        Scheduling.create_series(Map.put(params, :venue_id, venue_id), opts(context))
      end)
    end
  end

  @doc """
  Changes a series from `"from"` on. A late change has to be
  `confirmed?: true`, or it's `{:confirm, {:late, nights}}` and nothing happens.
  """
  @spec edit(String.t(), map(), context(), keyword()) :: result()
  def edit(series_id, fields, context, opts \\ []) do
    with {:ok, series} <- editable(series_id, context),
         {:ok, params} <- params(fields, series.timezone),
         {:ok, params} <- edit_params(series, fields, params),
         {:ok, venue} <- VenueInput.resolve(fields["venue"], context),
         :ok <- check(series, params, venue, context, opts[:confirmed?] || false) do
      VenueInput.save(venue, context, fn venue_id ->
        Scheduling.update_series(series, with_venue(params, venue_id), opts(context))
      end)
    end
  end

  @doc "A series the actor may change."
  @spec editable(String.t(), context()) :: {:ok, Series.t()} | {:refused, String.t()}
  def editable(series_id, %{guild: guild, actor: actor} = context) do
    with {:ok, _} <- Ash.Type.cast_input(:uuid, series_id),
         {:ok, series} <- Scheduling.get_series(series_id, opts(context)) do
      cond do
        series.status == :ended -> {:refused, "That series has ended."}
        Ash.can?({series, :update}, actor, tenant: guild) -> {:ok, series}
        true -> {:refused, "You're not allowed to do that."}
      end
    else
      _ -> {:refused, @not_found}
    end
  end

  @doc "The dates of a series' upcoming nights, as ISO dates, in order."
  @spec upcoming_dates(Series.t(), map()) :: [String.t()]
  def upcoming_dates(series, guild) do
    series.id
    |> Scheduling.list_series_nights!(tenant: guild, authorize?: false)
    |> Enum.map(&Date.to_iso8601(&1.occurrence_date))
    |> Enum.uniq()
  end

  ## Reading the fields

  defp params(fields, tz) do
    with {:ok, times} <- times(fields),
         {:ok, capacity} <- capacity(fields),
         {:ok, ends_on} <- last(fields, tz) do
      {:ok,
       fields
       |> text_params()
       |> Map.merge(times)
       |> Map.merge(capacity)
       |> Map.merge(ends_on)
       |> Map.merge(host(fields))}
    end
  end

  defp text_params(fields) do
    for {field, param} <- [{"title", :title}, {"notes", :description}],
        is_map_key(fields, field),
        into: %{},
        do: {param, blank_to_nil(fields[field])}
  end

  defp times(%{"time" => text}) do
    case TimeInput.parse_time_range(text || "") do
      {:ok, starts, ends} -> {:ok, %{start_time: starts, end_time: ends}}
      {:error, message} -> {:invalid, message}
    end
  end

  defp times(_fields), do: {:ok, %{}}

  defp capacity(%{"capacity" => text}) do
    case blank_to_nil(text) do
      nil ->
        {:ok, %{capacity: nil}}

      text ->
        case Integer.parse(text) do
          {number, ""} -> {:ok, %{capacity: number}}
          _ -> {:invalid, "Capacity must be a whole number, or empty for no limit."}
        end
    end
  end

  defp capacity(_fields), do: {:ok, %{}}

  defp last(%{"last" => text}, tz) do
    case blank_to_nil(text) do
      nil -> {:ok, %{ends_on: nil}}
      text -> with {:ok, date} <- date(text, tz), do: {:ok, %{ends_on: date}}
    end
  end

  defp last(_fields, _tz), do: {:ok, %{}}

  defp first(text, tz) do
    case blank_to_nil(text) do
      nil -> {:ok, tz |> DateTime.now!() |> DateTime.to_date()}
      text -> date(text, tz)
    end
  end

  defp date(text, tz) do
    case TimeInput.parse_date(text, tz) do
      {:ok, date} -> {:ok, date}
      {:error, message} -> {:invalid, message}
    end
  end

  defp host(%{"host" => id}), do: %{default_host_id: blank_to_nil(id)}
  defp host(_fields), do: %{}

  ## The rule

  defp new_rule(fields) do
    with {:ok, weekday} <- weekday(fields["day"]),
         {:ok, every} <- every(fields["every"]) do
      {:ok, Map.merge(%{interval: 1, weekday: weekday}, every)}
    end
  end

  # What's picked replaces its part of the rule; the rest stays.
  defp edit_params(series, fields, params) do
    with {:ok, from} <- from(fields["from"]),
         {:ok, weekday} <- maybe(fields["day"], &weekday/1),
         {:ok, every} <- maybe(fields["every"], &every/1) do
      params = if from, do: Map.put(params, :from, from), else: params

      case {weekday, every} do
        {nil, nil} ->
          {:ok, params}

        _ ->
          rule =
            series.recurrence
            |> Map.take([:frequency, :interval, :weekday, :nth])
            |> Map.merge(every || %{})
            |> Map.merge(if weekday, do: %{weekday: weekday}, else: %{})

          {:ok, Map.put(params, :recurrence, rule)}
      end
    end
  end

  defp maybe(nil, _fun), do: {:ok, nil}
  defp maybe(value, fun), do: fun.(value)

  defp weekday(text) when text in ~w(1 2 3 4 5 6 7), do: {:ok, String.to_integer(text)}
  defp weekday(_text), do: {:invalid, "Pick a day."}

  defp every(text) do
    case @every[text] do
      nil -> {:invalid, "Pick how often."}
      every -> {:ok, every}
    end
  end

  defp from(nil), do: {:ok, nil}

  defp from(text) do
    case Date.from_iso8601(text) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:invalid, "Pick a date from the list."}
    end
  end

  ## Saving

  # Builds the change without making it, to see whether it's valid and which
  # nights it would change late.
  defp check(_series, _params, _venue, _context, true), do: :ok

  # A new venue has to exist for the change to be valid, so it's added for the
  # check and taken back with it.
  defp check(series, params, {:new, name}, context, false) do
    {:error, {:checked, result}} =
      TableTime.Repo.transaction(fn ->
        result =
          case Scheduling.create_venue(
                 %{name: name},
                 opts(context) ++ [return_notifications?: true]
               ) do
            {:ok, venue, _notifications} ->
              check(series, params, {:existing, venue.id}, context, false)

            {:error, error} ->
              {:invalid, ErrorText.from(error)}
          end

        TableTime.Repo.rollback({:checked, result})
      end)

    result
  end

  defp check(series, params, venue, %{guild: guild} = context, false) do
    changeset =
      Ash.Changeset.for_update(
        series,
        :update,
        with_venue(params, VenueInput.placeholder_id(venue)),
        opts(context)
      )

    cond do
      not changeset.valid? ->
        {:invalid, ErrorText.from(Ash.Error.to_error_class(changeset.errors))}

      (nights = Propagation.late_nights(changeset, guild)) != [] ->
        {:confirm, {:late, nights}}

      true ->
        :ok
    end
  end

  defp with_venue(params, nil), do: params
  defp with_venue(params, venue_id), do: Map.put(params, :venue_id, venue_id)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  defp opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
