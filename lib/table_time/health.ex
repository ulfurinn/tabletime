defmodule TableTime.Health do
  @moduledoc """
  Checks used by the k8s probes.
  """

  alias Ecto.Adapters.SQL

  @doc "Asks the database for its version, which proves the connection works."
  @spec database() :: {:ok, String.t()} | {:error, Exception.t()}
  def database do
    case SQL.query(TableTime.Repo, "SHOW server_version", []) do
      {:ok, %{rows: [[version]]}} -> {:ok, version}
      {:error, error} -> {:error, error}
    end
  rescue
    error -> {:error, error}
  end
end
