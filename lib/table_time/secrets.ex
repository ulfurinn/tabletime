defmodule TableTime.Secrets do
  @moduledoc """
  Secrets AshAuthentication asks for at runtime: the token signing secret and
  the Discord OAuth client.
  """

  use AshAuthentication.Secret

  alias TableTime.Accounts.User

  def secret_for([:authentication, :tokens, :signing_secret], User, _opts, _context) do
    Application.fetch_env(:table_time, :token_signing_secret)
  end

  def secret_for([:authentication, :strategies, :discord, :client_id], User, _opts, _context) do
    discord(:client_id)
  end

  def secret_for([:authentication, :strategies, :discord, :client_secret], User, _opts, _ctx) do
    discord(:client_secret)
  end

  # The callback base; AshAuthentication appends `/user/discord/callback`.
  def secret_for([:authentication, :strategies, :discord, :redirect_uri], User, _opts, _ctx) do
    {:ok, TableTimeWeb.Endpoint.url() <> "/auth"}
  end

  defp discord(key) do
    case Application.get_env(:table_time, :discord, [])[key] do
      nil -> :error
      value -> {:ok, value}
    end
  end
end
