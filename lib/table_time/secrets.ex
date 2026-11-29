defmodule TableTime.Secrets do
  use AshAuthentication.Secret

  def secret_for(
        [:authentication, :tokens, :signing_secret],
        TableTime.Accounts.User,
        _opts,
        _context
      ) do
    Application.fetch_env(:table_time, :token_signing_secret)
  end
end
