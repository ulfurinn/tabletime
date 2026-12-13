defmodule TableTime.Discord.PayloadsTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.Payloads
  alias TableTime.Scheduling

  setup do
    guild = guild_fixture()
    %{guild: guild, host: member_fixture(guild, %{global_name: "Kim"})}
  end

  defp loaded(ctx, attrs, opts \\ []) do
    venue = venue_fixture(ctx.guild, opts[:venue] || %{name: "Game café", address: "Main St 1"})
    session = session_fixture(ctx.guild, ctx.host, Map.put(attrs, :venue_id, venue.id))

    Scheduling.get_session!(session.id,
      tenant: ctx.guild,
      authorize?: false,
      load: Payloads.loads()
    )
  end

  defp buttons(message) do
    for row <- message.components, button <- row.components, into: %{} do
      {button.custom_id, button}
    end
  end

  test "an event is external, with the venue as its location", ctx do
    session = loaded(ctx, %{title: "Night"})
    event = Payloads.event(session, ctx.guild)

    assert event.name == "Night"
    assert event.entity_type == 3
    assert event.privacy_level == 2
    assert event.entity_metadata.location == "Game café, Main St 1"
    assert event.scheduled_start_time == DateTime.to_iso8601(session.starts_at)
    assert event.scheduled_end_time == DateTime.to_iso8601(session.ends_at)
  end

  test "a venue without an address shows its name only", ctx do
    session = loaded(ctx, %{}, venue: %{name: "Kim's"})
    assert Payloads.event(session, ctx.guild).entity_metadata.location == "Kim's"
  end

  test "a message has the details, the counts and the buttons", ctx do
    session = loaded(ctx, %{title: "Night", planned_games: ["Azul", "Catan"]})
    message = Payloads.message(session, ctx.guild)
    [embed] = message.embeds
    text = inspect(embed)

    assert embed.title == "Night"
    assert embed.url =~ "/g/#{ctx.guild.id}/sessions/#{session.id}"
    assert text =~ "<t:#{DateTime.to_unix(session.starts_at)}:F>"
    assert text =~ "Game café"
    assert text =~ "Kim"
    assert text =~ "Azul"
    assert text =~ "0 going · 0 interested"

    buttons = buttons(message)
    refute buttons["join:#{session.id}"].disabled
    assert buttons["leave:#{session.id}"]
  end

  test "a session whose day is being voted on says so in its title", ctx do
    session = loaded(ctx, %{title: "Night"})
    dates = Enum.map([5, 6], &Date.add(Date.utc_today(), &1))
    date_poll_fixture(ctx.guild, ctx.host, session, dates)
    session = Ash.load!(session, Payloads.loads(), tenant: ctx.guild, authorize?: false)

    assert Payloads.event(session, ctx.guild).name == "Night (day to be decided)"
    assert [%{title: "Night (day to be decided)"}] = Payloads.message(session, ctx.guild).embeds
  end

  test "Join is disabled when full", ctx do
    session = loaded(ctx, %{capacity: 1})
    Scheduling.join_session!(session.id, actor: ctx.host, tenant: ctx.guild, authorize?: false)
    session = Ash.load!(session, Payloads.loads(), tenant: ctx.guild, authorize?: false)

    message = Payloads.message(session, ctx.guild)

    assert buttons(message)["join:#{session.id}"].disabled
    assert inspect(message) =~ "1/1 going"
  end

  test "a cancelled or finished session has no buttons", ctx do
    session = loaded(ctx, %{})

    assert Payloads.message(%{session | status: :cancelled}, ctx.guild).components == []
    assert Payloads.message(%{session | status: :completed}, ctx.guild).components == []
    assert inspect(Payloads.message(%{session | status: :cancelled}, ctx.guild)) =~ "Cancelled"

    over = %{session | ends_at: DateTime.add(DateTime.utc_now(), -60)}
    assert Payloads.message(over, ctx.guild).components == []
  end

  test "nothing in a message can ping, and everything fits Discord's limits", ctx do
    long = String.duplicate("🎲@everyone ", 800)

    session =
      loaded(
        ctx,
        %{
          title: String.slice("@everyone <@1> 🎲" <> String.duplicate("x", 100), 0, 100),
          description: long,
          planned_games: List.duplicate(String.duplicate("g", 90), 30)
        },
        venue: %{name: long, address: long}
      )

    event = Payloads.event(session, ctx.guild)
    message = Payloads.message(session, ctx.guild)
    [embed] = message.embeds

    # Mentions only ping from a message's content.
    refute Map.has_key?(message, :content)
    assert message.allowed_mentions == %{parse: []}

    assert size(event.name) <= 100
    assert size(event.description) <= 1000
    assert size(event.entity_metadata.location) <= 100
    assert size(embed.title) <= 256
    assert size(embed.description) <= 4096
    for field <- embed.fields, do: assert(size(field.value) in 1..1024)

    total =
      size(embed.title) + size(embed.description) +
        Enum.sum_by(embed.fields, &(size(&1.name) + size(&1.value)))

    assert total <= 6000
  end

  # Discord counts UTF-16 code units.
  defp size(text), do: div(byte_size(:unicode.characters_to_binary(text, :utf8, :utf16)), 2)

  describe "reading an event back" do
    test "the event's fields are what's sent", ctx do
      session = loaded(ctx, %{title: "Night", description: "Bring snacks"})
      event = Payloads.event(session, ctx.guild)
      fields = Payloads.event_fields(session, ctx.guild)

      assert fields.name == event.name
      assert fields.description == event.description
      assert fields.location == event.entity_metadata.location
      assert fields.starts_at == session.starts_at
      assert fields.ends_at == session.ends_at
    end

    test "our link and the planned games are taken off the description", ctx do
      session = loaded(ctx, %{title: "Night", planned_games: ["Azul"]})
      url = Payloads.url(session, ctx.guild)
      discord = %{description: "#{url}\n\nBring snacks\n\nAzul"}

      assert Payloads.read_back(discord, session, ctx.guild) == %{description: "Bring snacks"}
    end

    test "a description of only our link is none", ctx do
      session = loaded(ctx, %{title: "Night"})
      discord = %{description: Payloads.url(session, ctx.guild)}

      assert Payloads.read_back(discord, session, ctx.guild) == %{description: nil}
    end

    test "a description that didn't fit isn't read back", ctx do
      session = loaded(ctx, %{title: "Night", description: String.duplicate("a", 1000)})
      assert Payloads.read_back(%{description: "short"}, session, ctx.guild) == %{}
    end

    test "the day-pending mark is taken off the name", ctx do
      session = %{loaded(ctx, %{title: "Night"}) | day_pending?: true}
      discord = %{name: "Friday (day to be decided)"}

      assert Payloads.read_back(discord, session, ctx.guild) == %{title: "Friday"}
    end

    test "a name of 100 UTF-16 units with emoji fits", ctx do
      title = String.duplicate("🎲", 50)
      session = loaded(ctx, %{title: title})

      assert Payloads.read_back(%{name: "🎲"}, session, ctx.guild) == %{title: "🎲"}
    end

    test "times and the location are passed through", ctx do
      session = loaded(ctx, %{title: "Night"})

      discord = %{
        location: "Home",
        starts_at: ~U[2026-12-20 17:00:00Z],
        ends_at: ~U[2026-12-20 22:00:00Z]
      }

      assert Payloads.read_back(discord, session, ctx.guild) == discord
    end
  end
end
