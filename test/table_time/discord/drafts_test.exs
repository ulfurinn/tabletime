defmodule TableTime.Discord.DraftsTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.Drafts

  test "a draft is found by its user in its guild" do
    key = Drafts.put("user", "guild", %{a: 1})
    assert Drafts.fetch(key, "user", "guild") == {:ok, %{a: 1}}
    assert Drafts.fetch(key, "other", "guild") == :error
    assert Drafts.fetch(key, "user", "other") == :error
    assert Drafts.fetch("nope", "user", "guild") == :error
  end

  test "keys fit in a custom ID" do
    assert byte_size(Drafts.put("user", "guild", %{})) <= 40
  end

  test "taking a draft works once, and only for its owner" do
    key = Drafts.put("user", "guild", %{a: 1})
    assert Drafts.take(key, "other", "guild") == :error
    assert Drafts.take(key, "user", "guild") == {:ok, %{a: 1}}
    assert Drafts.take(key, "user", "guild") == :error
  end

  test "drafts expire" do
    key = Drafts.put("user", "guild", %{a: 1}, 0)
    assert Drafts.fetch(key, "user", "guild") == :error
    assert Drafts.take(key, "user", "guild") == :error
  end
end
