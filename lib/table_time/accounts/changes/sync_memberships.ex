defmodule TableTime.Accounts.Changes.SyncMemberships do
  @moduledoc """
  After a Discord login, syncs the user's guild memberships with the OAuth
  access token from the login. See `TableTime.Accounts.MembershipSync`.
  """

  use Ash.Resource.Change

  alias TableTime.Accounts.MembershipSync

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, user ->
      %{"access_token" => token} = Ash.Changeset.get_argument(changeset, :oauth_tokens)

      case MembershipSync.sync(user, token) do
        :ok -> {:ok, user}
        {:error, reason} -> {:error, "couldn't load your Discord servers: #{inspect(reason)}"}
      end
    end)
  end
end
