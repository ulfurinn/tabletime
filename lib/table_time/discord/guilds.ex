defmodule TableTime.Discord.Guilds do
  @moduledoc "Keeps the guild records in line with the servers the bot is in."

  require Ash.Query

  alias TableTime.Discord.InterestSync
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Guild

  @doc """
  The bot is in this server: it joined, reconnected, or the server was renamed.
  Interest may have changed while it was away.
  """
  @spec available(%{id: integer(), name: String.t()}) :: :ok
  def available(%{id: id, name: name}) do
    id
    |> Scheduling.provision_guild!(name, authorize?: false)
    |> InterestSync.request_all()
  end

  @doc "The bot was removed from this server."
  @spec removed(integer()) :: :ok
  def removed(id) do
    Guild |> Ash.Query.filter(discord_id == ^id and active?) |> deactivate()
  end

  @doc "The bot connected, and is in exactly these servers."
  @spec ready([integer()]) :: :ok
  def ready(ids) do
    Guild |> Ash.Query.filter(discord_id not in ^ids and active?) |> deactivate()
  end

  defp deactivate(query) do
    Ash.bulk_update!(query, :deactivate, %{}, authorize?: false, strategy: [:atomic, :stream])
    :ok
  end
end
