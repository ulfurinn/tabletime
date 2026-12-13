defmodule TableTime.Discord.VenueInput do
  @moduledoc """
  The venue people picked or typed in Discord: `"id:<venue id>"` from the
  suggestions, or a name, which is added if it's new. Shared by bookings and
  series.
  """

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.TextFields
  alias TableTime.Scheduling
  alias TableTime.Scheduling.{Series, Session, Venue}

  @type resolved :: nil | {:existing, String.t()} | {:new, String.t()}

  @doc "`nil` leaves the venue alone; an empty name is refused."
  @spec resolve(String.t() | nil, map()) :: {:ok, resolved()} | {:invalid, String.t()}
  def resolve(nil, _context), do: {:ok, nil}

  def resolve("id:" <> id, context) do
    with {:ok, _} <- Ash.Type.cast_input(:uuid, id),
         {:ok, venue} <- Ash.get(Venue, id, TextFields.opts(context)) do
      {:ok, {:existing, venue.id}}
    else
      _ -> {:invalid, "That venue isn't here. Pick a venue from the list."}
    end
  end

  def resolve(text, context) do
    case String.trim(text) do
      "" ->
        {:invalid, "Pick a venue."}

      name ->
        wanted = String.downcase(name)
        venues = Scheduling.list_venues!(TextFields.opts(context))

        case Enum.find(venues, &(String.downcase(&1.name) == wanted)) do
          nil -> {:ok, {:new, name}}
          venue -> {:ok, {:existing, venue.id}}
        end
    end
  end

  @doc """
  A venue ID to check a change with, without adding a new venue: a made-up
  one for a new venue, as it doesn't matter which.
  """
  @spec placeholder_id(resolved()) :: String.t() | nil
  def placeholder_id({:new, _}), do: Ash.UUID.generate()
  def placeholder_id({:existing, id}), do: id
  def placeholder_id(nil), do: nil

  @doc """
  Runs `fun` with the venue's ID (`nil` to leave it alone), adding a new
  venue first; the two come together or not at all.
  """
  @spec save(resolved(), map(), (String.t() | nil -> {:ok, struct()} | {:error, term()})) ::
          {:ok, struct()} | {:invalid, String.t()} | {:refused, String.t()}
  def save({:new, name}, context, fun) do
    [Venue, Session, Series]
    |> Ash.transact(fn ->
      # An error rolls the transaction back.
      with {:ok, venue} <- Scheduling.create_venue(%{name: name}, TextFields.opts(context)),
           {:ok, record} <- fun.(venue.id) do
        record
      end
    end)
    |> result()
  end

  def save({:existing, id}, _context, fun), do: result(fun.(id))
  def save(nil, _context, fun), do: result(fun.(nil))

  @doc "Puts the venue in the params, unless it's left alone."
  @spec with_venue(map(), String.t() | nil) :: map()
  def with_venue(params, nil), do: params
  def with_venue(params, venue_id), do: Map.put(params, :venue_id, venue_id)

  defp result({:ok, record}), do: {:ok, record}
  defp result({:error, %Ash.Error.Forbidden{} = error}), do: {:refused, ErrorText.from(error)}
  defp result({:error, error}), do: {:invalid, ErrorText.from(error)}
end
