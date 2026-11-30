defmodule TableTime.Accounts.Changes.SetDiscordProfile do
  @moduledoc """
  Copies the Discord profile from the OAuth `user_info` (the response of
  `GET /users/@me`) onto the user.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    info = Ash.Changeset.get_argument(changeset, :user_info)

    Ash.Changeset.change_attributes(changeset, %{
      discord_id: String.to_integer(info["id"]),
      username: info["username"],
      global_name: info["global_name"],
      avatar: info["avatar"]
    })
  end
end
