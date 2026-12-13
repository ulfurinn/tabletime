defmodule TableTime.InteractionHelpers do
  @moduledoc """
  Discord interactions as the consumer hands them on, and what the bot
  answered. Needs `TableTime.DiscordStub.stub_rest/1` to accept the answer.
  """

  import ExUnit.Assertions

  alias TableTime.Discord.Interactions
  alias TableTime.Fixtures

  def discord_member(attrs \\ %{}) do
    id = Fixtures.unique_discord_id()

    Enum.into(attrs, %{
      discord_id: id,
      username: "user#{id}",
      global_name: nil,
      avatar: nil,
      nick: nil,
      roles: [],
      permissions: 0
    })
  end

  @doc "The Discord side of an existing user."
  def member_of(user, attrs \\ %{}) do
    discord_member(
      Enum.into(attrs, %{discord_id: user.discord_id, username: user.username, permissions: 0})
    )
  end

  def command(guild, path, options, member, users \\ %{}),
    do: interaction(guild, :command, member, %{path: path, options: options, users: users})

  def component(guild, custom_id, member),
    do: interaction(guild, :component, member, %{custom_id: custom_id})

  def modal(guild, custom_id, fields, member),
    do: interaction(guild, :modal, member, %{custom_id: custom_id, fields: fields})

  def autocomplete(guild, path, {name, value} = focused, member \\ discord_member()) do
    interaction(guild, :autocomplete, member, %{
      path: path,
      options: %{name => value},
      focused: focused
    })
  end

  defp interaction(guild, kind, member, attrs) do
    Map.merge(
      %{
        id: 1,
        token: "tok",
        kind: kind,
        guild_id: guild.discord_id,
        path: [nil],
        options: %{},
        focused: nil,
        custom_id: nil,
        fields: %{},
        member: member,
        users: %{}
      },
      attrs
    )
  end

  @doc "Handles the interaction, which mustn't crash, and returns the one answer it got."
  def interact(interaction) do
    response = interact_failing(interaction)
    refute text(response) == "Something went wrong. Try again."
    response
  end

  @doc "Like `interact/1`, for a handler that may crash."
  def interact_failing(interaction) do
    assert :ok = Interactions.handle(interaction)
    assert_received {:discord, :post, ["interactions", "1", "tok", "callback"], response}
    refute_received {:discord, :post, ["interactions" | _], _}
    response
  end

  def text(response), do: response["data"]["content"]
  def choices(response), do: response["data"]["choices"]

  @doc "The custom IDs of the answer's buttons, by label."
  def buttons(response) do
    for row <- response["data"]["components"] || [],
        button <- row["components"],
        into: %{},
        do: {button["label"], button["custom_id"]}
  end

  @doc "A modal answer's text inputs, as `custom_id => prefilled value`."
  def inputs(response) do
    for row <- response["data"]["components"],
        input <- row["components"],
        into: %{},
        do: {input["custom_id"], input["value"]}
  end
end
