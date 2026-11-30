defmodule TableTime.Accounts.Changes.LinkDiscordIdentity do
  @moduledoc """
  After a user is created on the fly from a Discord interaction, records
  their Discord identity, so that a later web login resolves to them.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, user ->
      TableTime.Accounts.UserIdentity
      |> Ash.Changeset.for_create(
        :upsert,
        %{
          user_id: user.id,
          strategy: "discord",
          user_info: %{"id" => to_string(user.discord_id)},
          oauth_tokens: %{}
        },
        authorize?: false
      )
      |> Ash.create!()

      {:ok, user}
    end)
  end
end
