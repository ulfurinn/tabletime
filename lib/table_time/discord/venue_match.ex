defmodule TableTime.Discord.VenueMatch do
  @moduledoc """
  The venue a Discord event's location names: one whose location reads the
  same as events show it (`name, address`), or failing that one with that
  name, ignoring case. A location that matches neither becomes a new venue,
  which a moderator can merge if it was a typo.
  """

  alias TableTime.Scheduling

  @spec find_or_create(map(), String.t()) :: Scheduling.Venue.t()
  def find_or_create(guild, location) do
    wanted = normalize(location)
    venues = Scheduling.list_venues!(tenant: guild, authorize?: false)

    Enum.find(venues, &(normalize(rendered(&1)) == wanted)) ||
      Enum.find(venues, &(normalize(&1.name) == wanted)) ||
      Scheduling.create_venue!(%{name: String.trim(location)}, tenant: guild, authorize?: false)
  end

  defp rendered(%{address: address} = venue) when address in [nil, ""], do: venue.name
  defp rendered(venue), do: "#{venue.name}, #{venue.address}"

  defp normalize(text), do: text |> String.trim() |> String.downcase()
end
