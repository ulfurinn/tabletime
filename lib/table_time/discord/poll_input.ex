defmodule TableTime.Discord.PollInput do
  @moduledoc """
  Starts and runs date polls from what people typed in Discord, like
  `TableTime.Discord.Booking` does for sessions. `fields` is a plain map of
  strings:

    * `"venue"`: `"id:<venue id>"`, or a name, which is added if it's new
    * `"title"`, `"capacity"`, `"notes"`
    * `"days"`: the candidate days, comma-separated, e.g. `tue, thu, 20 dec`
    * `"time"`: the time of day on each, e.g. `19:00–23:00`
    * `"closes"`: when voting ends, like a session's start; empty for the default

  Days and the deadline are read in the server's time zone for a new session,
  and in the session's own for one that exists. Results are `{:ok, _}`,
  `{:invalid, message}` or `{:refused, message}`.
  """

  alias TableTime.Discord.Booking
  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.TextFields
  alias TableTime.Discord.TimeInput
  alias TableTime.Discord.VenueInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Changes.SetTimesFromLocal
  alias TableTime.Scheduling.Session

  @type context :: %{:guild => map(), :actor => map(), optional(atom()) => term()}
  @type result :: {:ok, term()} | {:invalid, String.t()} | {:refused, String.t()}

  @no_poll "That session has no open poll."
  @pick_day "Pick a day from the list."

  @doc "Reads comma-separated days, each as `TimeInput.parse_date/3` does."
  @spec parse_days(String.t(), String.t(), DateTime.t()) ::
          {:ok, [Date.t()]} | {:error, String.t()}
  def parse_days(text, tz, now \\ DateTime.utc_now()) do
    text
    |> String.split(",")
    |> Enum.reduce_while({:ok, []}, fn part, {:ok, dates} ->
      case TimeInput.parse_date(part, tz, now) do
        {:ok, date} -> {:cont, {:ok, [date | dates]}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
    |> case do
      {:ok, dates} -> {:ok, Enum.reverse(dates)}
      error -> error
    end
  end

  @doc "Books a session on days to be voted on."
  @spec book(map(), context()) :: result()
  def book(fields, %{guild: guild} = context) do
    tz = guild.default_timezone

    with {:ok, params} <- params(fields, tz),
         {:ok, venue} <- VenueInput.resolve(fields["venue"] || "", context) do
      VenueInput.save(venue, context, fn venue_id ->
        Scheduling.book_undecided(Map.put(params, :venue_id, venue_id), TextFields.opts(context))
      end)
    end
  end

  @doc "Opens a poll on a session that already has a day."
  @spec open(String.t(), map(), context()) :: result()
  def open(session_id, fields, context) do
    with {:ok, session} <- Booking.editable(session_id, context),
         {:ok, days} <- days(fields["days"], session.timezone),
         {:ok, closes} <- closes(fields["closes"], session.timezone) do
      params = %{session_id: session.id, dates: days, closes_at: closes}
      result(Scheduling.open_date_poll(params, TextFields.opts(context)))
    end
  end

  @doc """
  Closes a session's poll on a day: an option's ID, or, with `nil`, the one
  the votes favour. `{:ok, {:decided, date}}`, or `{:ok, :cancelled}` when no
  day is left to decide on.
  """
  @spec close(String.t(), String.t() | nil, context()) :: result()
  def close(session_id, day, context) do
    with {:ok, session} <- Booking.editable(session_id, context),
         {:ok, poll} <- poll(session, context),
         {:ok, option_id} <- option_id(poll, TextFields.blank_to_nil(day)) do
      opts = [load: [:decided_option]] ++ TextFields.opts(context)

      case Scheduling.decide_date_poll(poll, %{option_id: option_id}, opts) do
        {:ok, %{decided_option: nil}} -> {:ok, :cancelled}
        {:ok, decided} -> {:ok, {:decided, decided.decided_option.date}}
        {:error, error} -> error(error)
      end
    end
  end

  @doc "Cancels a session's poll, leaving the session as it is."
  @spec cancel(String.t(), context()) :: result()
  def cancel(session_id, context) do
    with {:ok, session} <- Booking.editable(session_id, context),
         {:ok, poll} <- poll(session, context) do
      result(Scheduling.cancel_date_poll(poll, TextFields.opts(context)))
    end
  end

  @doc "A session's open poll, with its days."
  @spec poll(Session.t(), context()) :: {:ok, struct()} | {:invalid, String.t()}
  def poll(session, context) do
    case Scheduling.get_open_poll(session.id, TextFields.opts(context)) do
      {:ok, poll} -> {:ok, poll}
      {:error, _} -> {:invalid, @no_poll}
    end
  end

  ## Reading the fields

  defp params(fields, tz) do
    with {:ok, days} <- days(fields["days"], tz),
         {:ok, {starts, ends}} <- time(fields["time"]),
         {:ok, closes} <- closes(fields["closes"], tz),
         {:ok, capacity} <- TextFields.capacity(fields) do
      {:ok,
       fields
       |> TextFields.text_params([{"title", :title}, {"notes", :description}])
       |> Map.merge(capacity)
       |> Map.merge(%{dates: days, start_time: starts, end_time: ends, closes_at: closes})}
    end
  end

  defp days(text, tz) do
    case parse_days(text || "", tz) do
      {:ok, days} -> {:ok, days}
      {:error, message} -> {:invalid, message}
    end
  end

  defp time(text) do
    case TimeInput.parse_time_range(text || "") do
      {:ok, starts, ends} -> {:ok, {starts, ends}}
      {:error, message} -> {:invalid, message}
    end
  end

  # Empty is the default deadline, which the domain works out.
  defp closes(text, tz) do
    case TextFields.blank_to_nil(text) do
      nil ->
        {:ok, nil}

      text ->
        with {:ok, naive} <- TimeInput.parse_start(text, tz),
             {:ok, utc} <- SetTimesFromLocal.to_utc(naive, tz) do
          {:ok, utc}
        else
          :error -> {:invalid, "That time doesn't exist, as the clocks skip it."}
          {:error, message} -> {:invalid, message}
        end
    end
  end

  # No day: the votes decide. A day is an option's ID, from the suggestions.
  defp option_id(_poll, nil), do: {:ok, nil}

  defp option_id(poll, day) do
    case Enum.find(poll.options, &(&1.id == day)) do
      nil -> {:invalid, @pick_day}
      option -> {:ok, option.id}
    end
  end

  defp result({:ok, record}), do: {:ok, record}
  defp result({:error, error}), do: error(error)

  defp error(%Ash.Error.Forbidden{} = error), do: {:refused, ErrorText.from(error)}
  defp error(error), do: {:invalid, ErrorText.from(error)}
end
