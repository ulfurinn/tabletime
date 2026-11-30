defmodule TableTime.Accounts.UserIdentity do
  @moduledoc """
  Links a user to their Discord identity (strategy `discord`, uid = the
  Discord user ID), as AshAuthentication's OAuth2 strategy requires: a
  returning login is matched by this link, never by a profile field. Holds
  the latest OAuth tokens from the login.

  Users created on the fly by the bot get the link too (without tokens), so
  their first web login finds the same user.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Accounts,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshAuthentication.UserIdentity]

  user_identity do
    user_resource TableTime.Accounts.User
  end

  postgres do
    table "user_identities"
    repo TableTime.Repo

    references do
      reference :user, on_delete: :delete
    end
  end
end
