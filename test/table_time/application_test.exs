defmodule TableTime.ApplicationTest do
  use ExUnit.Case, async: true

  # Jobs broadcast over PubSub and build links with the endpoint, and some may
  # be due at once.
  test "Oban starts after what its jobs use" do
    # Last started first.
    started =
      TableTime.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(&elem(&1, 0))
      |> Enum.reverse()

    position = fn id -> Enum.find_index(started, &(&1 == id)) end

    for id <- [TableTime.Repo, Phoenix.PubSub.Supervisor, TableTimeWeb.Endpoint] do
      assert position.(id), inspect(id)
      assert position.(Oban) > position.(id), inspect(id)
    end
  end
end
