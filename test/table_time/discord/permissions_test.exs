defmodule TableTime.Discord.PermissionsTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias TableTime.Discord.Permissions

  @guild %{id: 1, owner_id: 99}
  @roles [
    %{id: 1, permissions: 1 <<< 11},
    %{id: 2, permissions: 1 <<< 33},
    %{id: 3, permissions: 1 <<< 5},
    %{id: 4, permissions: 1 <<< 3}
  ]

  defp compute(user_id, role_ids), do: Permissions.compute(user_id, role_ids, @roles, @guild)

  test "everyone gets the @everyone role, whose ID is the guild's" do
    assert compute(5, []) == 1 <<< 11
  end

  test "roles add up" do
    permissions = compute(5, [2, 3])

    assert Permissions.manage_events?(permissions)
    assert Permissions.manage_guild?(permissions)
  end

  test "other members' roles don't count" do
    refute Permissions.manage_events?(compute(5, [3]))
    refute Permissions.manage_guild?(compute(5, [2]))
  end

  test "Administrator and the owner may do everything" do
    for permissions <- [compute(5, [4]), compute(99, [])] do
      assert Permissions.manage_events?(permissions)
      assert Permissions.manage_guild?(permissions)
    end
  end

  test "unknown roles are ignored" do
    assert compute(5, [12_345]) == 1 <<< 11
  end
end
