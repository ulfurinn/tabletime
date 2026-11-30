defmodule TableTime.Discord.Drafts do
  @moduledoc """
  What someone has typed or is about to confirm, between two interactions: a
  custom ID is too short to carry it. Kept in memory for 15 minutes on the bot
  node, and only for the person and guild it belongs to.
  """

  use GenServer

  @ttl :timer.minutes(15)
  @purge_every :timer.minutes(1)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Keeps a draft, and returns its key."
  @spec put(String.t(), String.t(), map(), non_neg_integer()) :: String.t()
  def put(user_id, guild_id, draft, ttl \\ @ttl) do
    key = Base.url_encode64(:crypto.strong_rand_bytes(15))
    :ets.insert(__MODULE__, {key, {user_id, guild_id}, draft, now() + ttl})
    key
  end

  @spec fetch(String.t(), String.t(), String.t()) :: {:ok, map()} | :error
  def fetch(key, user_id, guild_id) do
    owner = {user_id, guild_id}
    now = now()

    case :ets.lookup(__MODULE__, key) do
      [{^key, ^owner, draft, expires}] when expires > now -> {:ok, draft}
      _ -> :error
    end
  end

  @doc "Fetches a draft and removes it, so that only one caller gets it."
  @spec take(String.t(), String.t(), String.t()) :: {:ok, map()} | :error
  def take(key, user_id, guild_id) do
    with {:ok, _} <- fetch(key, user_id, guild_id),
         [{_key, _owner, draft, _expires}] <- :ets.take(__MODULE__, key) do
      {:ok, draft}
    else
      _ -> :error
    end
  end

  @impl true
  def init(nil) do
    :ets.new(__MODULE__, [:named_table, :public, read_concurrency: true])
    schedule_purge()
    {:ok, nil}
  end

  @impl true
  def handle_info(:purge, state) do
    :ets.select_delete(__MODULE__, [{{:_, :_, :_, :"$1"}, [{:"=<", :"$1", now()}], [true]}])
    schedule_purge()
    {:noreply, state}
  end

  defp schedule_purge, do: Process.send_after(self(), :purge, @purge_every)
  defp now, do: System.monotonic_time(:millisecond)
end
