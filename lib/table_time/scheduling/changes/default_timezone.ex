defmodule TableTime.Scheduling.Changes.DefaultTimezone do
  @moduledoc """
  Fills in the session's time zone from the guild's default when none is
  given. A guild is usually one city, so forms don't ask for it.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    if Ash.Changeset.get_attribute(changeset, :timezone) do
      changeset
    else
      guild = Ash.get!(TableTime.Scheduling.Guild, changeset.tenant, authorize?: false)
      Ash.Changeset.force_change_attribute(changeset, :timezone, guild.default_timezone)
    end
  end
end
