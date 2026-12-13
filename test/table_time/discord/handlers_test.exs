defmodule TableTime.Discord.HandlersTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning

  @expired "That form expired. Run the command again."

  setup do
    stub_rest(fn :post, ["interactions" | _], _ -> {204, nil} end)
    guild = set_up_guild_fixture(%{default_timezone: "Europe/Stockholm"})
    host = member_fixture(guild)
    venue = venue_fixture(guild, %{name: "Game Café"})
    %{guild: guild, host: host, venue: venue, member: member_of(host)}
  end

  defp book_form(ctx, venue) do
    interact(command(ctx.guild, ["tabletime", "book"], %{"venue" => venue}, ctx.member))
  end

  defp submit(ctx, form, fields, member \\ nil) do
    fields = Map.merge(inputs(form), fields)
    interact(modal(ctx.guild, form["data"]["custom_id"], fields, member || ctx.member))
  end

  defp press(ctx, response, label, member \\ nil) do
    interact(component(ctx.guild, buttons(response)[label], member || ctx.member))
  end

  defp sessions(ctx),
    do: Scheduling.list_sessions!(tenant: ctx.guild, authorize?: false, load: [:venue])

  defp venues(ctx),
    do: Scheduling.list_venues!(tenant: ctx.guild, authorize?: false) |> Enum.map(& &1.name)

  defp iso(naive), do: Calendar.strftime(naive, "%Y-%m-%d %H:%M")

  defp hours_from_now(hours) do
    DateTime.utc_now()
    |> DateTime.shift_zone!("Europe/Stockholm")
    |> DateTime.add(hours * 3600)
    |> DateTime.to_naive()
    |> NaiveDateTime.truncate(:second)
    |> Map.put(:second, 0)
  end

  defp fields(attrs \\ %{}) do
    Enum.into(attrs, %{
      "title" => "Friday games",
      "start" => iso(local_in(7, 19)),
      "end" => "23:00",
      "capacity" => "",
      "notes" => ""
    })
  end

  describe "/tabletime book" do
    test "opens a form, and books what's typed in it", ctx do
      form = book_form(ctx, "id:#{ctx.venue.id}")
      assert form["type"] == 9
      assert Map.keys(inputs(form)) == ~w(capacity end notes start title)

      response = submit(ctx, form, fields(%{"capacity" => "4", "notes" => "Bring snacks"}))

      assert [session] = sessions(ctx)
      assert session.title == "Friday games"
      assert session.host_id == ctx.host.id
      assert session.venue_id == ctx.venue.id
      assert session.capacity == 4
      assert session.description == "Bring snacks"
      assert session.timezone == "Europe/Stockholm"

      assert TableTimeWeb.TimeFormat.to_local(session.starts_at, session.timezone) ==
               local_in(7, 19)

      assert text(response) =~ "Friday games"
      assert text(response) =~ "<t:#{DateTime.to_unix(session.starts_at)}:F>"
    end

    test "a new venue is added", ctx do
      submit(ctx, book_form(ctx, "Kim's place"), fields())

      assert [%{venue: %{name: "Kim's place"}}] = sessions(ctx)
    end

    test "a venue typed in full is the existing one, whatever its case", ctx do
      submit(ctx, book_form(ctx, " game café "), fields())

      assert [%{venue_id: venue_id}] = sessions(ctx)
      assert venue_id == ctx.venue.id
    end

    test "a venue isn't added when the session isn't booked", ctx do
      response = submit(ctx, book_form(ctx, "New place"), fields(%{"start" => "soon"}))
      assert text(response) =~ "fri 19:00"

      past = iso(local_in(-2, 19))
      response = submit(ctx, book_form(ctx, "New place"), fields(%{"start" => past}))
      assert text(response) == "Start must be in the future."

      assert venues(ctx) == ["Game Café"]
      assert sessions(ctx) == []
    end

    test "another server's venue is out of reach", ctx do
      theirs = venue_fixture(guild_fixture())
      response = submit(ctx, book_form(ctx, "id:#{theirs.id}"), fields())

      assert text(response) =~ "venue"
      assert sessions(ctx) == []
    end

    test "mistakes come back with the reason and the typed text", ctx do
      form = book_form(ctx, "New place")
      response = submit(ctx, form, fields(%{"capacity" => "many", "notes" => "Typed a lot"}))
      assert text(response) =~ "Capacity"

      again = press(ctx, response, "Try again")
      assert again["type"] == 9
      assert %{"capacity" => "many", "notes" => "Typed a lot"} = inputs(again)

      submit(ctx, again, %{"capacity" => "3"})
      assert [%{capacity: 3, venue: %{name: "New place"}}] = sessions(ctx)
    end

    test "an end before the start, and a skipped hour, come back too", ctx do
      ends = iso(local_in(6, 19))
      response = submit(ctx, book_form(ctx, "X"), fields(%{"end" => ends}))
      assert text(response) == "End must be after the start."
      assert buttons(response)["Try again"]

      response = submit(ctx, book_form(ctx, "X"), fields(%{"start" => "2027-03-28 02:30"}))
      assert text(response) =~ "clocks"
      assert buttons(response)["Try again"]
    end

    test "submitting the same form twice books once", ctx do
      form = book_form(ctx, "X")
      submit(ctx, form, fields())

      assert text(submit(ctx, form, fields())) == @expired
      assert [_] = sessions(ctx)
    end

    test "someone else can't submit the form", ctx do
      form = book_form(ctx, "X")
      other = member_of(member_fixture(ctx.guild))

      assert text(submit(ctx, form, fields(), other)) == @expired
      assert sessions(ctx) == []
    end

    test "venues are suggested, with a way to add what's typed", ctx do
      venue_fixture(guild_fixture(), %{name: "Game elsewhere"})

      suggest = fn typed ->
        path = ["tabletime", "book"]
        choices(interact(autocomplete(ctx.guild, path, {"venue", typed}, ctx.member)))
      end

      assert suggest.("") == [%{"name" => "Game Café", "value" => "id:#{ctx.venue.id}"}]

      assert suggest.("game") == [
               %{"name" => "Game Café", "value" => "id:#{ctx.venue.id}"},
               %{"name" => "Add “game”", "value" => "game"}
             ]

      assert [%{"value" => "id:" <> _}] = suggest.("game café")

      long = String.duplicate("x", 150)
      assert [%{"name" => name, "value" => value}] = suggest.(long)
      assert String.length(name) <= 100 and String.length(value) <= 100
    end
  end

  describe "/tabletime book, typed out" do
    defp book(ctx, options) do
      options = Map.put_new(options, "venue", "id:#{ctx.venue.id}")
      interact(command(ctx.guild, ["tabletime", "book"], options, ctx.member))
    end

    test "with a title, start and end it books at once", ctx do
      response = book(ctx, fields(%{"capacity" => "4", "notes" => "Bring snacks"}))

      assert response["type"] == 4
      assert [session] = sessions(ctx)
      assert %{title: "Friday games", capacity: 4, description: "Bring snacks"} = session
      assert session.venue_id == ctx.venue.id
      assert text(response) =~ "Booked: Friday games"
      assert text(response) =~ "<t:#{DateTime.to_unix(session.starts_at)}:F>"
    end

    test "with less, the form opens with what was typed", ctx do
      form = book(ctx, %{"title" => "Friday games", "end" => "+4h"})

      assert form["type"] == 9
      assert %{"title" => "Friday games", "end" => "+4h"} = inputs(form)
      assert sessions(ctx) == []

      submit(ctx, form, %{"start" => iso(local_in(7, 19))})
      assert [%{title: "Friday games"}] = sessions(ctx)
    end

    test "a mistake says so, and trying again opens the form with what was typed", ctx do
      response = book(ctx, %{"title" => "Games", "start" => "soon", "end" => "23:00"})

      assert text(response) =~ "I couldn't read that start"
      assert sessions(ctx) == []

      again = press(ctx, response, "Try again")
      assert again["type"] == 9
      assert %{"title" => "Games", "start" => "soon", "end" => "23:00"} = inputs(again)

      submit(ctx, again, %{"start" => iso(local_in(7, 19))})
      assert [%{title: "Games"}] = sessions(ctx)
    end

    test "a new venue is added once", ctx do
      book(ctx, Map.put(fields(), "venue", "Kim's place"))
      assert [%{venue: %{name: "Kim's place"}}] = sessions(ctx)
      assert Enum.sort(venues(ctx)) == ["Game Café", "Kim's place"]
    end
  end

  describe "suggested times" do
    defp suggest(ctx, subcommand, {_name, _typed} = focused, others \\ %{}) do
      ctx.guild
      |> autocomplete(["tabletime", subcommand], focused, ctx.member)
      |> Map.update!(:options, &Map.merge(others, &1))
      |> interact()
      |> choices()
    end

    test "say how a start was read", ctx do
      assert suggest(ctx, "book", {"start", "2027-01-15 19:00"}) ==
               [%{"name" => "Fri 15 Jan 2027, 19:00", "value" => "2027-01-15 19:00"}]

      assert suggest(ctx, "book", {"start", " "}) == []
    end

    test "say when a start can't be read, and still take what's typed", ctx do
      assert [%{"name" => name, "value" => "soon"}] = suggest(ctx, "book", {"start", "soon"})
      assert name =~ "I couldn't read that start"
      assert String.length(name) <= 100
    end

    test "say how an end was read, and how long that is", ctx do
      start = %{"start" => "2027-01-15 19:00"}

      assert suggest(ctx, "book", {"end", "+4h"}, start) ==
               [%{"name" => "Fri 15 Jan 2027, 23:00 · 4h", "value" => "23:00"}]

      assert [%{"name" => "Sat 16 Jan 2027, 01:30 · 6h 30m"}] =
               suggest(ctx, "book", {"end", "1:30"}, start)

      assert [%{"name" => "I couldn't read that end" <> _, "value" => "late"}] =
               suggest(ctx, "book", {"end", "late"}, start)
    end

    test "an end over a clock change counts the hours that pass", ctx do
      start = %{"start" => "2027-03-27 22:00"}

      assert [%{"name" => "Sun 28 Mar 2027, 03:00 · 4h"}] =
               suggest(ctx, "book", {"end", "+4h"}, start)
    end

    test "an end needs a start that can be read", ctx do
      assert suggest(ctx, "book", {"end", "23:00"}) == []
      assert suggest(ctx, "book", {"end", "23:00"}, %{"start" => "soon"}) == []
    end

    test "when changing a session, an end goes from its start unless another is typed", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      day = Calendar.strftime(local_in(7, 18), "%a %-d %b %Y")

      assert suggest(ctx, "edit", {"end", "22:00"}, %{"session" => session.id}) ==
               [%{"name" => "#{day}, 22:00 · 4h", "value" => "22:00"}]

      others = %{"session" => session.id, "start" => "2027-01-15 19:00"}

      assert [%{"name" => "Fri 15 Jan 2027, 22:00 · 3h"}] =
               suggest(ctx, "edit", {"end", "22:00"}, others)
    end
  end

  test "a capacity out of range is refused in so many words", ctx do
    for {capacity, text} <- [{"0", "Capacity must be"}, {"99999", "10000"}] do
      response = submit(ctx, book_form(ctx, "Somewhere"), fields(%{"capacity" => capacity}))
      assert text(response) =~ text
      assert Map.has_key?(buttons(response), "Try again")
    end

    assert sessions(ctx) == []
  end

  describe "/tabletime edit" do
    setup ctx do
      %{session: session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id, capacity: 5})}
    end

    defp edit_form(ctx, opts \\ %{}, member \\ nil) do
      options = Enum.into(opts, %{"session" => ctx.session.id})
      interact(command(ctx.guild, ["tabletime", "edit"], options, member || ctx.member))
    end

    defp soon(ctx) do
      now = DateTime.utc_now() |> DateTime.truncate(:second) |> Map.put(:second, 0)

      Ash.Seed.update!(ctx.session, %{
        starts_at: DateTime.add(now, 6 * 3600),
        ends_at: DateTime.add(now, 9 * 3600)
      })
    end

    defp reload(ctx), do: Ash.reload!(ctx.session, tenant: ctx.guild, authorize?: false)

    test "the form is prefilled, and submitting it unchanged changes nothing", ctx do
      form = edit_form(ctx)

      assert %{"title" => "Game night", "capacity" => "5", "end" => "23:00"} = inputs(form)
      submit(ctx, form, %{})

      assert Map.take(reload(ctx), [:title, :starts_at, :ends_at, :capacity, :venue_id]) ==
               Map.take(ctx.session, [:title, :starts_at, :ends_at, :capacity, :venue_id])
    end

    test "changes are applied, and cleared fields are cleared", ctx do
      response = submit(ctx, edit_form(ctx), %{"title" => "Renamed", "capacity" => ""})

      assert text(response) =~ "Renamed"
      assert %{title: "Renamed", capacity: nil} = reload(ctx)
    end

    test "only what was changed in the form is saved, so others' edits meanwhile stay", ctx do
      form = edit_form(ctx)
      Ash.Seed.update!(ctx.session, %{capacity: 8, description: "Changed meanwhile"})

      submit(ctx, form, %{"title" => "Renamed"})
      assert %{title: "Renamed", capacity: 8, description: "Changed meanwhile"} = reload(ctx)
    end

    test "a changed end comes with its start", ctx do
      submit(ctx, edit_form(ctx), %{"end" => "22:00"})
      assert reload(ctx).starts_at == ctx.session.starts_at
      refute reload(ctx).ends_at == ctx.session.ends_at
    end

    test "the venue can be moved", ctx do
      assert text(edit_form(ctx, %{"venue" => "Elsewhere"})) =~ "Changed"
      assert Ash.load!(reload(ctx), :venue, authorize?: false).venue.name == "Elsewhere"
    end

    test "notes too long for a form are left alone", ctx do
      notes = String.duplicate("n", 4500)
      Ash.Seed.update!(ctx.session, %{description: notes})

      form = edit_form(ctx)
      refute Map.has_key?(inputs(form), "notes")
      submit(ctx, form, %{"title" => "Renamed"})

      assert %{title: "Renamed", description: ^notes} = reload(ctx)
    end

    # Discord counts UTF-16 code units, and refuses a form that's over.
    test "what doesn't fit in the form is left alone", ctx do
      title = String.duplicate("🎲", 60)
      notes = String.duplicate("🎲", 2500)
      TableTime.TimeTravel.set(ctx.session, title: title, description: notes, capacity: 1_000_000)

      form = edit_form(ctx)
      assert form["type"] == 9
      assert Map.keys(inputs(form)) == ~w(end start)
      submit(ctx, form, %{"end" => "22:00"})

      assert %{title: ^title, description: ^notes, capacity: 1_000_000} = reload(ctx)
      refute reload(ctx).ends_at == ctx.session.ends_at
    end

    test "what just fits is in the form", ctx do
      Ash.Seed.update!(ctx.session, %{
        title: String.duplicate("🎲", 50),
        description: String.duplicate("🎲", 2000),
        capacity: 10_000
      })

      assert Map.keys(inputs(edit_form(ctx))) == ~w(capacity end notes start title)
    end

    test "only the host and moderators may", ctx do
      assert text(edit_form(ctx, %{}, discord_member())) == "You're not allowed to do that."

      moderator = discord_member(%{permissions: 1 <<< 33})
      submit(ctx, edit_form(ctx, %{}, moderator), %{"title" => "Moderated"}, moderator)
      assert reload(ctx).title == "Moderated"
    end

    test "an unknown session says so", ctx do
      assert text(edit_form(ctx, %{"session" => "typed text"})) =~ "Pick a session"
      assert text(edit_form(ctx, %{"session" => Ash.UUID.generate()})) =~ "Pick a session"

      other = set_up_guild_fixture()
      theirs = session_fixture(other, member_fixture(other))
      assert text(edit_form(ctx, %{"session" => theirs.id})) =~ "Pick a session"
    end

    test "a late change asks first, and is made once confirmed", ctx do
      soon(ctx)
      later = hours_from_now(8)

      response = submit(ctx, edit_form(ctx), %{"start" => iso(later), "end" => "+3h"})
      assert text(response) =~ LateWarning.text()
      refute reload(ctx).late_announcement_pending?

      confirmed = press(ctx, response, "Change it anyway")
      assert confirmed["type"] == 7
      assert reload(ctx).late_announcement_pending?

      assert text(press(ctx, response, "Change it anyway")) == @expired
    end

    test "a late move to a new venue asks before adding it", ctx do
      soon(ctx)
      response = edit_form(ctx, %{"venue" => "Elsewhere"})

      assert text(response) =~ LateWarning.text()
      assert venues(ctx) == ["Game Café"]
    end

    test "a late change can be dropped", ctx do
      soon(ctx)

      response =
        submit(ctx, edit_form(ctx), %{"start" => iso(hours_from_now(8)), "end" => "+3h"})

      dropped = press(ctx, response, "Discard")

      assert dropped["type"] == 7
      refute reload(ctx).late_announcement_pending?
      assert text(press(ctx, response, "Change it anyway")) == @expired
    end

    test "other edits close to the start don't ask", ctx do
      soon(ctx)
      submit(ctx, edit_form(ctx), %{"title" => "Renamed"})
      assert reload(ctx).title == "Renamed"
    end

    test "what's typed out is changed at once, and nothing else", ctx do
      Ash.Seed.update!(ctx.session, %{description: "Changed meanwhile"})

      response = edit_form(ctx, %{"title" => "Renamed", "capacity" => "5"})
      assert response["type"] == 4
      assert text(response) =~ "Changed: Renamed"

      assert %{title: "Renamed", capacity: 5, description: "Changed meanwhile"} = reload(ctx)

      assert Map.take(reload(ctx), [:starts_at, :ends_at, :venue_id]) ==
               Map.take(ctx.session, [:starts_at, :ends_at, :venue_id])
    end

    test "a typed end keeps the start, and a typed start keeps the end's time", ctx do
      edit_form(ctx, %{"end" => "22:00"})
      assert reload(ctx).starts_at == ctx.session.starts_at
      assert reload(ctx).ends_at == DateTime.add(ctx.session.ends_at, -3600)

      edit_form(ctx, %{"start" => iso(local_in(8, 18))})
      assert reload(ctx).starts_at == DateTime.add(ctx.session.starts_at, 86_400)
      assert reload(ctx).ends_at == DateTime.add(ctx.session.ends_at, 86_400 - 3600)
    end

    test "moving a session whose day is voted on is refused in one sentence", ctx do
      date_poll_fixture(ctx.guild, ctx.host, ctx.session, [
        Date.add(Date.utc_today(), 5),
        Date.add(Date.utc_today(), 6)
      ])

      response = edit_form(ctx, %{"start" => iso(local_in(8, 18))})

      assert text(response) == "Start can't change while the day is being voted on."
      assert reload(ctx).starts_at == ctx.session.starts_at
    end

    test "a typed mistake says so, and trying again opens the form with it", ctx do
      response = edit_form(ctx, %{"start" => "soon"})
      assert text(response) =~ "I couldn't read that start"

      again = press(ctx, response, "Try again")
      assert %{"start" => "soon", "title" => "Game night"} = inputs(again)

      submit(ctx, again, %{"start" => iso(local_in(8, 18))})
      assert reload(ctx).starts_at == DateTime.add(ctx.session.starts_at, 86_400)
    end

    test "a late change typed out asks first, and is made once confirmed", ctx do
      soon(ctx)
      response = edit_form(ctx, %{"start" => iso(hours_from_now(8)), "end" => "+3h"})

      assert text(response) =~ LateWarning.text()
      refute reload(ctx).late_announcement_pending?

      press(ctx, response, "Change it anyway")
      assert reload(ctx).late_announcement_pending?
    end

    test "typed out, only the host and moderators may", ctx do
      assert text(edit_form(ctx, %{"title" => "Mine now"}, discord_member())) ==
               "You're not allowed to do that."

      assert reload(ctx).title == "Game night"
    end

    test "only sessions one may change are suggested", ctx do
      mine = ctx.session
      other = session_fixture(ctx.guild, member_fixture(ctx.guild), %{title: "Not mine"})

      suggest = fn member, typed ->
        path = ["tabletime", "edit"]
        choices = choices(interact(autocomplete(ctx.guild, path, {"session", typed}, member)))
        Enum.map(choices, & &1["value"])
      end

      assert suggest.(ctx.member, "") == [mine.id]
      assert suggest.(ctx.member, "GAME") == [mine.id]
      assert suggest.(ctx.member, "zzz") == []
      assert suggest.(discord_member(), "") == []

      moderator = discord_member(%{permissions: 1 <<< 33})
      assert Enum.sort(suggest.(moderator, "")) == Enum.sort([mine.id, other.id])
    end
  end

  describe "/tabletime cancel" do
    setup ctx do
      %{session: session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})}
    end

    defp cancel(ctx, member \\ nil) do
      options = %{"session" => ctx.session.id}
      interact(command(ctx.guild, ["tabletime", "cancel"], options, member || ctx.member))
    end

    test "asks first", ctx do
      response = cancel(ctx)
      assert text(response) =~ "Game night"
      refute text(response) =~ LateWarning.text()
      assert reload(ctx).status == :scheduled

      press(ctx, response, "Yes, cancel it")
      assert reload(ctx).status == :cancelled
    end

    test "warns when it's late", ctx do
      soon(ctx)
      assert text(cancel(ctx)) =~ LateWarning.text()
    end

    test "can be kept", ctx do
      press(ctx, cancel(ctx), "Keep it")
      assert reload(ctx).status == :scheduled
    end

    test "only the host and moderators may", ctx do
      assert text(cancel(ctx, discord_member())) == "You're not allowed to do that."
    end

    test "a session cancelled meanwhile says so", ctx do
      response = cancel(ctx)
      Scheduling.cancel_session!(ctx.session, tenant: ctx.guild, authorize?: false)
      assert is_binary(text(press(ctx, response, "Yes, cancel it")))
    end
  end

  describe "/tabletime calendar" do
    defp calendar(ctx, member),
      do: interact(command(ctx.guild, ["tabletime", "calendar"], %{}, member))

    test "gives out both feeds' links, only to whoever asked", ctx do
      response = calendar(ctx, ctx.member)
      assert response["data"]["flags"] == 64

      for path <- ["/ics/u/#{ctx.host.ics_token}.ics", "/ics/g/#{ctx.guild.ics_token}.ics"],
          url = TableTimeWeb.Endpoint.url() <> path do
        # In code, where Discord doesn't fetch links to preview them.
        assert text(response) =~ "`#{url}`"
        assert text(response) =~ "`#{String.replace(url, ~r/^https?/, "webcal")}`"
      end

      assert text(response) =~ "for Proton / Outlook web"
    end

    test "works for someone new to Table Time", ctx do
      member = discord_member()
      text = calendar(ctx, member) |> text()

      user =
        TableTime.Accounts.User
        |> Ash.get!([discord_id: member.discord_id], authorize?: false)

      assert text =~ "/ics/u/#{user.ics_token}.ics"
    end
  end

  describe "/tabletime sessions" do
    defp list(ctx),
      do: text(interact(command(ctx.guild, ["tabletime", "sessions"], %{}, ctx.member)))

    test "lists this server's upcoming sessions", ctx do
      session = session_fixture(ctx.guild, ctx.host, %{title: "Mine", venue_id: ctx.venue.id})
      other = guild_fixture()
      session_fixture(other, member_fixture(other), %{title: "Theirs"})

      list = list(ctx)
      assert list =~ "Mine"
      assert list =~ "<t:#{DateTime.to_unix(session.starts_at)}:F>"
      assert list =~ "Game Café"
      refute list =~ "Theirs"
    end

    test "fits as many as it can whole, and links to the rest", ctx do
      for _ <- 1..10 do
        session_fixture(ctx.guild, ctx.host, %{
          title: String.duplicate("🎲", 100),
          venue_id: ctx.venue.id
        })
      end

      list = list(ctx)
      lines = String.split(list, "\n")
      {rest, shown} = List.pop_at(lines, -1)

      assert list |> :unicode.characters_to_binary(:utf8, :utf16) |> byte_size() <= 2 * 2000
      assert shown != []
      for line <- shown, do: assert(line =~ ~r/^\[.+\]\(<http.+>\) · <t:\d+:F> · .+ going$/u)
      assert rest =~ "#{10 - length(shown)} more"
      assert rest =~ TableTimeWeb.Endpoint.url() <> "/g/#{ctx.guild.id}"
    end

    test "links to the rest when there are more than it lists", ctx do
      for _ <- 1..12,
          do: session_fixture(ctx.guild, ctx.host, %{title: "A", venue_id: ctx.venue.id})

      lines = ctx |> list() |> String.split("\n")
      {rest, shown} = List.pop_at(lines, -1)
      assert rest =~ "#{12 - length(shown)} more"
    end

    test "brackets in a title don't break its link", ctx do
      session_fixture(ctx.guild, ctx.host, %{title: "[Azul] night]", venue_id: ctx.venue.id})
      assert list(ctx) =~ "[(Azul) night)](<http"
    end

    test "says when there are none", ctx do
      assert list(ctx) =~ "No upcoming sessions"
    end
  end

  describe "voting on a poll's day" do
    setup ctx do
      session = session_fixture(ctx.guild, ctx.host, %{venue_id: ctx.venue.id})
      dates = Enum.map([5, 6], &Date.add(Date.utc_today(), &1))
      date_poll_fixture(ctx.guild, ctx.host, session, dates)
      %{poll: Scheduling.get_open_poll!(session.id, actor: ctx.host, tenant: ctx.guild)}
    end

    defp vote(ctx, option),
      do: text(interact(component(ctx.guild, "vote:#{option.id}", ctx.member)))

    defp day(option), do: Calendar.strftime(option.date, "%a %-d %b")

    test "pressing a day votes, pressing again takes it back", ctx do
      [option | _] = ctx.poll.options

      assert vote(ctx, option) == "You voted for #{day(option)}."
      assert vote(ctx, option) == "You took back your vote for #{day(option)}."
    end

    test "pressing a day on a closed poll says the vote is over", ctx do
      [option | _] = ctx.poll.options
      Scheduling.cancel_date_poll!(ctx.poll, actor: ctx.host, tenant: ctx.guild)

      assert vote(ctx, option) == "The vote is over."
    end

    test "pressing a day that has started says so", ctx do
      [option | _] = ctx.poll.options
      TableTime.TimeTravel.set(option, date: Date.add(Date.utc_today(), -1))

      assert vote(ctx, option) == "That day has already started."
    end
  end
end
