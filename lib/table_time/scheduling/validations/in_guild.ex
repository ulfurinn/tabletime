defmodule TableTime.Scheduling.Validations.InGuild do
  @moduledoc """
  Validates that a series' venue and default host, when they're being
  changed, belong to the series' guild: the venue is one of its venues, and
  the host is one of its members. The ids come in as plain attributes, so
  nothing else checks them against the tenant.

      validate TableTime.Scheduling.Validations.InGuild
  """

  use Ash.Resource.Validation

  require Ash.Query

  alias TableTime.Accounts.GuildMembership
  alias TableTime.Scheduling.Venue

  @impl true
  def validate(changeset, _opts, _context) do
    guild_id = Ash.ToTenant.to_tenant(changeset.tenant, changeset.resource)

    with :ok <- venue(Ash.Changeset.fetch_change(changeset, :venue_id), changeset.tenant) do
      host(Ash.Changeset.fetch_change(changeset, :default_host_id), guild_id)
    end
  end

  defp venue({:ok, id}, tenant) when is_binary(id) do
    case Ash.get(Venue, id, tenant: tenant, authorize?: false) do
      {:ok, _} -> :ok
      {:error, _} -> {:error, field: :venue_id, message: "is not a venue of this server"}
    end
  end

  defp venue(_change, _tenant), do: :ok

  defp host({:ok, id}, guild_id) when is_binary(id) do
    member? =
      GuildMembership
      |> Ash.Query.filter(user_id == ^id and guild_id == ^guild_id)
      |> Ash.exists?(authorize?: false)

    if member?,
      do: :ok,
      else: {:error, field: :default_host_id, message: "is not a member of this server"}
  end

  defp host(_change, _guild_id), do: :ok
end
