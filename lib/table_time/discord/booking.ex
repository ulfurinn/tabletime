defmodule TableTime.Discord.Booking do
  @moduledoc """
  Books or changes a session from text people typed. `fields` is a plain map
  of strings, whatever it was collected with (a form today; command options
  could be another way in):

    * `"title"`, `"start"`, `"end"`, `"capacity"`, `"notes"`
    * `"venue"`: `"id:<venue id>"`, or a name, which is added if it's new

  A field that isn't there is left alone; an empty one is cleared.
  """

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.TimeInput
  alias TableTime.Discord.VenueInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Session

  @type context :: %{:guild => map(), :actor => map(), optional(atom()) => term()}
  @type result ::
          {:ok, Session.t()} | {:confirm, :late} | {:invalid, String.t()} | {:refused, String.t()}

  @not_found "Pick a session from the list."

  @doc "Books a session."
  @spec book(map(), context()) :: result()
  def book(fields, %{guild: guild} = context) do
    with {:ok, params} <- params(fields, guild.default_timezone),
         {:ok, venue} <- VenueInput.resolve(fields["venue"], context) do
      VenueInput.save(venue, context, fn venue_id ->
        params = Map.put(params, :venue_id, venue_id)
        Scheduling.create_session(params, opts(context))
      end)
    end
  end

  @doc """
  Changes a session. A late change has to be `confirmed?: true`, or it's
  `{:confirm, :late}` and nothing happens.
  """
  @spec edit(String.t(), map(), context(), keyword()) :: result()
  def edit(session_id, fields, context, opts \\ []) do
    with {:ok, session} <- editable(session_id, context),
         {:ok, params} <- params(fields, session.timezone),
         {:ok, venue} <- VenueInput.resolve(fields["venue"], context),
         :ok <- check(session, params, venue, context, opts[:confirmed?] || false) do
      VenueInput.save(venue, context, fn venue_id ->
        Scheduling.update_session(session, with_venue(params, venue_id), opts(context))
      end)
    end
  end

  @doc "Cancels a session."
  @spec cancel(String.t(), context()) :: result()
  def cancel(session_id, context) do
    with {:ok, session} <- editable(session_id, context) do
      case Scheduling.cancel_session(session, opts(context)) do
        {:ok, session} -> {:ok, session}
        {:error, %Ash.Error.Forbidden{} = error} -> {:refused, ErrorText.from(error)}
        {:error, error} -> {:invalid, ErrorText.from(error)}
      end
    end
  end

  @doc "A session the actor may change."
  @spec editable(String.t(), context()) :: {:ok, Session.t()} | {:refused, String.t()}
  def editable(session_id, %{guild: guild, actor: actor} = context) do
    with {:ok, _} <- Ash.Type.cast_input(:uuid, session_id),
         {:ok, session} <- Scheduling.get_session(session_id, opts(context)) do
      if Ash.can?({session, :update}, actor, tenant: guild),
        do: {:ok, session},
        else: {:refused, "You're not allowed to do that."}
    else
      _ -> {:refused, @not_found}
    end
  end

  ## Reading the fields

  defp params(fields, tz) do
    with {:ok, times} <- times(fields, tz),
         {:ok, capacity} <- capacity(fields) do
      {:ok,
       fields
       |> text_params()
       |> Map.merge(times)
       |> Map.merge(capacity)}
    end
  end

  defp text_params(fields) do
    for {field, param} <- [{"title", :title}, {"notes", :description}],
        is_map_key(fields, field),
        into: %{},
        do: {param, blank_to_nil(fields[field])}
  end

  defp times(%{"start" => starts, "end" => ends}, tz) do
    with {:ok, starts} <- TimeInput.parse_start(starts || "", tz),
         {:ok, ends} <- TimeInput.parse_end(ends || "", starts, tz) do
      {:ok, %{starts_at_local: starts, ends_at_local: ends}}
    else
      {:error, message} -> {:invalid, message}
    end
  end

  defp times(_fields, _tz), do: {:ok, %{}}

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

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  ## Saving

  # Builds the change without making it: that's enough to know whether it's
  # valid and whether it's late. A new venue isn't added just to find out.
  defp check(_session, _params, _venue, _context, true), do: :ok

  defp check(session, params, venue, context, false) do
    changeset =
      Ash.Changeset.for_update(
        session,
        :update,
        with_venue(params, VenueInput.placeholder_id(venue)),
        opts(context)
      )

    cond do
      not changeset.valid? ->
        {:invalid, ErrorText.from(Ash.Error.to_error_class(changeset.errors))}

      Ash.Changeset.get_attribute(changeset, :late_change?) ->
        {:confirm, :late}

      true ->
        :ok
    end
  end

  defp with_venue(params, nil), do: params
  defp with_venue(params, venue_id), do: Map.put(params, :venue_id, venue_id)

  defp opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
