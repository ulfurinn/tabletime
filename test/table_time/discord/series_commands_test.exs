defmodule TableTime.Discord.SeriesCommandsTest do
  use TableTime.DataCase, async: true

  import Bitwise
  import TableTime.DiscordStub
  import TableTime.Fixtures
  import TableTime.InteractionHelpers

  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning

  setup do
    stub_rest(fn _, _, _ -> {200, %{"id" => "500"}} end)
    guild = set_up_guild_fixture()
    owner = member_fixture(guild)
    series = series_fixture(guild, owner, %{title: "Board games"})
    %{guild: guild, owner: owner, series: series, member: member_of(owner)}
  end

  defp run(ctx, name, member \\ nil) do
    options = %{"series" => ctx.series.id}
    interact(command(ctx.guild, ["tabletime", "series", name], options, member || ctx.member))
  end

  defp press(ctx, response, label),
    do: interact(component(ctx.guild, buttons(response)[label], ctx.member))

  defp status(ctx), do: Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false).status

  test "list shows the series with their rule and next night", ctx do
    paused = series_fixture(ctx.guild, ctx.owner, %{title: "Quiet one"})
    Scheduling.pause_series!(paused, tenant: ctx.guild, authorize?: false)
    ended = series_fixture(ctx.guild, ctx.owner, %{title: "Gone"})
    Scheduling.end_series!(ended, tenant: ctx.guild, authorize?: false)

    list =
      text(interact(command(ctx.guild, ["tabletime", "series", "list"], %{}, ctx.member)))

    assert list =~ "Board games"
    assert list =~ "Every "
    assert list =~ "(<#{TableTimeWeb.Endpoint.url()}/g/#{ctx.guild.id}/series/#{ctx.series.id}>)"
    assert list =~ ~r/next <t:\d+:F>/
    assert list =~ "Quiet one"
    assert list =~ "paused"
    refute list =~ "Gone"
  end

  test "list says when there are none", ctx do
    Scheduling.end_series!(ctx.series, tenant: ctx.guild, authorize?: false)

    list =
      text(interact(command(ctx.guild, ["tabletime", "series", "list"], %{}, ctx.member)))

    assert list =~ "No series yet. Start one with /tabletime series new."
  end

  test "pause and resume", ctx do
    assert text(run(ctx, "pause")) =~ "Paused"
    assert status(ctx) == :paused

    assert text(run(ctx, "pause")) =~ "isn't running"

    assert text(run(ctx, "resume")) =~ "Resumed"
    assert status(ctx) == :active
  end

  test "only the owner and moderators may", ctx do
    assert text(run(ctx, "pause", discord_member())) == "You're not allowed to do that."
    assert status(ctx) == :active

    run(ctx, "pause", discord_member(%{permissions: 1 <<< 33}))
    assert status(ctx) == :paused
  end

  test "end asks first", ctx do
    response = run(ctx, "end")
    assert text(response) =~ "Board games"
    assert status(ctx) == :active

    press(ctx, response, "Keep it")
    assert status(ctx) == :active

    response = run(ctx, "end")
    assert text(press(ctx, response, "Yes, end it")) =~ "Ended"
    assert status(ctx) == :ended
  end

  test "an unknown series says so", ctx do
    options = %{"series" => Ecto.UUID.generate()}
    response = interact(command(ctx.guild, ["tabletime", "series", "pause"], options, ctx.member))
    assert text(response) =~ "find"
  end

  test "only series one may change are suggested", ctx do
    other = series_fixture(ctx.guild, member_fixture(ctx.guild), %{title: "Not mine"})

    suggest = fn member, typed ->
      path = ["tabletime", "series", "pause"]
      choices = choices(interact(autocomplete(ctx.guild, path, {"series", typed}, member)))
      Enum.map(choices, & &1["value"])
    end

    assert suggest.(ctx.member, "") == [ctx.series.id]
    assert suggest.(ctx.member, "BOARD") == [ctx.series.id]
    assert suggest.(ctx.member, "zzz") == []

    moderator = discord_member(%{permissions: 1 <<< 33})
    assert Enum.sort(suggest.(moderator, "")) == Enum.sort([ctx.series.id, other.id])
  end

  describe "new" do
    defp new_command(ctx, options, users \\ %{}) do
      options =
        Map.merge(
          %{"venue" => "id:#{ctx.series.venue_id}", "day" => "2", "every" => "1w"},
          options
        )

      interact(command(ctx.guild, ["tabletime", "series", "new"], options, ctx.member, users))
    end

    defp submit(ctx, form, fields),
      do: interact(modal(ctx.guild, form["data"]["custom_id"], fields, ctx.member))

    @typed %{
      "title" => "Tuesday games",
      "time" => "19:00–23:00",
      "first" => "",
      "capacity" => "",
      "notes" => ""
    }

    defp by_title(ctx, title) do
      ctx.guild
      |> then(&Scheduling.list_series!(tenant: &1, authorize?: false))
      |> Enum.find(&(&1.title == title))
    end

    test "opens a form, and starts the series from it", ctx do
      form = new_command(ctx, %{})
      assert form["data"]["title"] == "Start a series"
      assert Map.keys(inputs(form)) == Enum.sort(~w(title time first capacity notes))

      reply = text(submit(ctx, form, @typed))

      assert reply =~
               ~r/Started “Tuesday games”: Every Tuesday, 19:00–23:00, first night <t:\d+:D>\./

      series = by_title(ctx, "Tuesday games")
      assert reply =~ TableTimeWeb.Links.series(series, ctx.guild)
      assert series.owner_id == ctx.owner.id
    end

    test "a picked host who's new to Table Time hosts the series", ctx do
      picked = discord_member()
      form = new_command(ctx, %{"host" => picked.discord_id}, %{picked.discord_id => picked})

      # Nobody is added for a form that's never sent.
      assert {:ok, nil} =
               Ash.get(TableTime.Accounts.User, %{discord_id: picked.discord_id},
                 authorize?: false,
                 error?: false
               )

      submit(ctx, form, @typed)

      series = by_title(ctx, "Tuesday games")
      host = Ash.get!(TableTime.Accounts.User, series.default_host_id, authorize?: false)
      assert host.discord_id == picked.discord_id
    end

    test "a host who isn't a member of the server is refused", ctx do
      response = new_command(ctx, %{"host" => 12_345}, %{})
      assert text(response) == "Pick someone from this server."
      assert response["type"] == 4
    end

    test "a mistake can be fixed, with what was typed kept", ctx do
      form = new_command(ctx, %{})
      response = submit(ctx, form, %{@typed | "time" => "evening"})
      assert text(response) =~ "19:00–23:00"

      again = interact(component(ctx.guild, buttons(response)["Try again"], ctx.member))
      assert inputs(again)["time"] == "evening"
      assert inputs(again)["title"] == "Tuesday games"
      refute by_title(ctx, "Tuesday games")
    end
  end

  describe "edit" do
    defp edit_command(ctx, options, member \\ nil) do
      options = Map.merge(%{"series" => ctx.series.id}, options)
      interact(command(ctx.guild, ["tabletime", "series", "edit"], options, member || ctx.member))
    end

    defp submit_edit(ctx, form, fields),
      do: interact(modal(ctx.guild, form["data"]["custom_id"], fields, ctx.member))

    # What Discord sends back for an untouched form: every input, as text.
    defp filled(form), do: Map.new(inputs(form), fn {id, value} -> {id, value || ""} end)

    defp night_titles(ctx) do
      ctx.series.id
      |> Scheduling.list_series_nights!(tenant: ctx.guild, authorize?: false)
      |> Enum.map(&{&1.occurrence_date, &1.title})
    end

    test "opens a form with the series in it", ctx do
      form = edit_command(ctx, %{})
      assert form["data"]["title"] == "Change the series"

      assert inputs(form) == %{
               "title" => "Board games",
               "time" => "19:00–23:00",
               # Empty values aren't sent.
               "last" => nil,
               "capacity" => nil,
               "notes" => nil
             }
    end

    test "changes the nights from the one picked", ctx do
      [{first, _}, {second, _} | _] = night_titles(ctx)

      form = edit_command(ctx, %{"from" => Date.to_iso8601(second)})
      reply = text(submit_edit(ctx, form, %{filled(form) | "title" => "Renamed"}))
      assert reply =~ ~r/Changed “Renamed” from <t:\d+:D>\./

      titles = Map.new(night_titles(ctx))
      assert titles[first] == "Board games"
      assert titles[second] == "Renamed"
    end

    test "a series with no nights ahead changes from today, in its time zone", ctx do
      # Between them, these two are on another date than UTC at any hour.
      for tz <- ["Pacific/Kiritimati", "Etc/GMT+12"] do
        series = series_fixture(ctx.guild, ctx.owner, %{title: "Quiet", timezone: tz})
        series = Scheduling.pause_series!(series, tenant: ctx.guild, authorize?: false)
        ctx = %{ctx | series: series}

        form = edit_command(ctx, %{})
        today = tz |> DateTime.now!() |> DateTime.to_date()

        assert text(submit_edit(ctx, form, %{filled(form) | "title" => "Still quiet"})) ==
                 "Changed “Still quiet” from #{Calendar.strftime(today, "%a %-d %b")}.",
               tz
      end
    end

    test "a from date that isn't one of its nights is refused", ctx do
      assert text(edit_command(ctx, %{"from" => "1999-01-01"})) == "Pick a date from the list."
    end

    test "a description too long for the form is left out, and kept", ctx do
      long = String.duplicate("a", 4001)

      Scheduling.update_series!(ctx.series, %{description: long},
        tenant: ctx.guild,
        authorize?: false
      )

      form = edit_command(ctx, %{})
      refute Map.has_key?(inputs(form), "notes")
      submit_edit(ctx, form, %{filled(form) | "title" => "Renamed"})

      series = Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false)
      assert series.title == "Renamed"
      assert series.description == long
    end

    test "a late change lists the nights and waits for a yes", ctx do
      guild = set_up_guild_fixture(%{late_change_window_hours: 96})
      owner = member_fixture(guild)
      series = series_fixture(guild, owner, %{title: "Board games"})
      ctx = %{ctx | guild: guild, owner: owner, series: series, member: member_of(owner)}

      form = edit_command(ctx, %{})
      response = submit_edit(ctx, form, %{filled(form) | "time" => "20:00–23:00"})
      assert text(response) =~ LateWarning.text()
      assert text(response) =~ ~r/<t:\d+:F>/
      assert Ash.reload!(series, tenant: guild, authorize?: false).start_time == ~T[19:00:00]

      assert text(press(ctx, response, "Change it anyway")) =~ "Changed"
      assert Ash.reload!(series, tenant: guild, authorize?: false).start_time == ~T[20:00:00]
    end

    test "only what was changed in the form is saved, so others' edits meanwhile stay", ctx do
      form = edit_command(ctx, %{})

      Scheduling.update_series!(ctx.series, %{capacity: 8},
        tenant: ctx.guild,
        authorize?: false
      )

      response = submit_edit(ctx, form, %{filled(form) | "title" => "Renamed"})
      series = Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false)
      assert text(response) =~ "Changed"
      assert %{title: "Renamed", capacity: 8} = series
    end

    test "a form is used once", ctx do
      form = edit_command(ctx, %{})
      submit_edit(ctx, form, %{filled(form) | "title" => "Once"})
      assert text(submit_edit(ctx, form, %{filled(form) | "title" => "Twice"})) =~ "expired"
      assert Ash.reload!(ctx.series, tenant: ctx.guild, authorize?: false).title == "Once"
    end

    test "the first night is suggested from its upcoming nights", ctx do
      path = ["tabletime", "series", "edit"]

      response =
        interact(%{
          autocomplete(ctx.guild, path, {"from", ""}, ctx.member)
          | options: %{"series" => ctx.series.id, "from" => ""}
        })

      dates = night_titles(ctx) |> Enum.map(&Date.to_iso8601(elem(&1, 0))) |> Enum.uniq()
      assert Enum.map(choices(response), & &1["value"]) == Enum.take(dates, 25)
      assert hd(choices(response))["name"] =~ ~r/^\w{3} \d{1,2} \w{3}$/

      unknown =
        interact(%{
          autocomplete(ctx.guild, path, {"from", ""}, ctx.member)
          | options: %{"series" => "nope", "from" => ""}
        })

      assert choices(unknown) == []

      typed = fn text ->
        interact(%{
          autocomplete(ctx.guild, path, {"from", text}, ctx.member)
          | options: %{"series" => ctx.series.id, "from" => text}
        })
        |> choices()
        |> Enum.map(& &1["value"])
      end

      [first | _] = dates
      label = first |> Date.from_iso8601!() |> Calendar.strftime("%-d %b")
      assert first in typed.(String.upcase(label))
      assert typed.(first) == [first]
      assert typed.("zzz") == []
    end

    test "only the owner and moderators may", ctx do
      assert text(edit_command(ctx, %{}, discord_member())) == "You're not allowed to do that."
    end
  end
end
