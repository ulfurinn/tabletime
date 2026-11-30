defmodule TableTime.Accounts.Changes.LinkDiscordIdentity do
  @moduledoc """
  After a user is created on the fly from a Discord interaction, records
  their Discord identity, so that a later web login resolves to them. One who
  is already linked is left alone.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Accounts.UserIdentity

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, user ->
      unless linked?(user), do: link(user)
      {:ok, user}
    end)
  end

  # Linking again would replace the OAuth tokens of a login with nothing.
  defp linked?(user) do
    user_id = user.id

    UserIdentity
    |> Ash.Query.filter(user_id == ^user_id and strategy == "discord")
    |> Ash.exists?(authorize?: false)
  end

  defp link(user) do
    UserIdentity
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
  end
end
