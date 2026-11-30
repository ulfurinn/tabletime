defmodule TableTime.Accounts.UserTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Accounts

  describe "upsert_from_discord" do
    test "creates a user on first contact" do
      user =
        Accounts.upsert_user_from_discord!(%{discord_id: 42, username: "meeple"},
          authorize?: false
        )

      assert user.discord_id == 42
      assert is_binary(user.ics_token)
    end

    test "finds the same user again and refreshes the profile" do
      first =
        Accounts.upsert_user_from_discord!(%{discord_id: 43, username: "old"},
          authorize?: false
        )

      second =
        Accounts.upsert_user_from_discord!(
          %{discord_id: 43, username: "new", global_name: "New Name"},
          authorize?: false
        )

      assert second.id == first.id
      assert second.username == "new"
      assert second.ics_token == first.ics_token
      assert Ash.count!(Accounts.User, authorize?: false) == 1
    end

    test "is internal only" do
      assert {:error, %Ash.Error.Forbidden{}} =
               Accounts.upsert_user_from_discord(%{discord_id: 44, username: "x"})
    end
  end

  describe "set_timezone" do
    test "the user can set their own time zone" do
      user = user_fixture()

      assert {:ok, %{timezone: "Europe/Stockholm"}} =
               Accounts.set_user_timezone(user, "Europe/Stockholm", actor: user)
    end

    test "rejects unknown zones" do
      user = user_fixture()

      assert {:error, %Ash.Error.Invalid{}} =
               Accounts.set_user_timezone(user, "Nowhere/Land", actor: user)
    end

    test "nobody else can" do
      user = user_fixture()

      assert {:error, %Ash.Error.Forbidden{}} =
               Accounts.set_user_timezone(user, "Europe/Stockholm", actor: user_fixture())
    end
  end

  test "users can only read themselves" do
    user = user_fixture()
    _other = user_fixture()

    assert [%{id: id}] = Ash.read!(Accounts.User, actor: user)
    assert id == user.id
  end
end
