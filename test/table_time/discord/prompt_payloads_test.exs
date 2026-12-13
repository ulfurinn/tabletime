defmodule TableTime.Discord.PromptPayloadsTest do
  use ExUnit.Case, async: true

  alias TableTime.Discord.PromptPayloads

  @guild %{id: Ecto.UUID.generate()}

  defp line(n, changes) do
    Map.merge(
      %{
        id: Ecto.UUID.generate(),
        status: :open,
        name: String.duplicate("N", 100),
        location: String.duplicate("L", 100),
        starts_at: DateTime.add(DateTime.utc_now(), n, :day),
        ends_at: DateTime.add(DateTime.utc_now(), n, :day),
        creator_discord_id: 4200 + n,
        missing_permission?: true,
        session: nil
      },
      changes
    )
  end

  defp adopted(n) do
    line(n, %{
      status: :adopted,
      session: %{
        id: Ecto.UUID.generate(),
        title: String.duplicate("T", 100),
        starts_at: DateTime.add(DateTime.utc_now(), n, :day)
      }
    })
  end

  defp list, do: %{id: Ecto.UUID.generate(), mentioned?: false}

  test "a long list stays within Discord's limits, with a button only for lines shown" do
    prompts = Enum.map(1..30, &line(&1, %{})) ++ Enum.map(31..60, &adopted/1)

    message = PromptPayloads.list(list(), prompts, @guild)
    [%{description: description}] = message.embeds

    assert String.length(description) <= 4096
    assert String.length(message.content) <= 2000

    shown = description |> String.split("\n") |> Enum.count(&Regex.match?(~r/^\d+\. /, &1))

    manage =
      for row <- message.components,
          button <- row.components,
          String.starts_with?(button.custom_id, "prompt:manage:"),
          do: button

    assert shown > 0
    assert length(manage) == shown
  end
end
