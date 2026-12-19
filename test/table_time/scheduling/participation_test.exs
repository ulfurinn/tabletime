defmodule TableTime.Scheduling.ParticipationTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Discord.ErrorText
  alias TableTime.Scheduling

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    %{guild: guild, host: host}
  end

  defp join(ctx, session, user),
    do: Scheduling.join_session(session.id, actor: user, tenant: ctx.guild, authorize?: false)

  defp counts(ctx, session) do
    session
    |> Ash.load!([:going_count, :interested_count], tenant: ctx.guild, authorize?: false)
    |> Map.take([:going_count, :interested_count])
  end

  describe "join" do
    test "without a capacity anyone can join", ctx do
      session = session_fixture(ctx.guild, ctx.host)

      for _ <- 1..5, do: assert({:ok, _} = join(ctx, session, member_fixture(ctx.guild)))
      assert %{going_count: 5} = counts(ctx, session)
    end

    test "is refused once the capacity is reached", ctx do
      session = session_fixture(ctx.guild, ctx.host, %{capacity: 2})

      assert {:ok, _} = join(ctx, session, member_fixture(ctx.guild))
      assert {:ok, _} = join(ctx, session, member_fixture(ctx.guild))

      assert {:error, %Ash.Error.Invalid{} = error} =
               join(ctx, session, member_fixture(ctx.guild))

      assert Exception.message(error) =~ "full"
    end

    test "joining twice is a no-op, even when full", ctx do
      session = session_fixture(ctx.guild, ctx.host, %{capacity: 1})
      user = member_fixture(ctx.guild)

      {:ok, first} = join(ctx, session, user)
      {:ok, second} = join(ctx, session, user)

      assert first.id == second.id
      assert %{going_count: 1} = counts(ctx, session)
    end

    test "leaving frees a seat", ctx do
      session = session_fixture(ctx.guild, ctx.host, %{capacity: 1})
      {:ok, participant} = join(ctx, session, member_fixture(ctx.guild))

      :ok = Scheduling.leave_session(participant, tenant: ctx.guild, authorize?: false)

      assert {:ok, _} = join(ctx, session, member_fixture(ctx.guild))
    end

    test "is refused for a cancelled session", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      Scheduling.cancel_session!(session, tenant: ctx.guild, authorize?: false)

      assert {:error, %Ash.Error.Invalid{}} = join(ctx, session, member_fixture(ctx.guild))
    end

    test "is refused for a session with no day yet", ctx do
      session =
        Scheduling.book_undecided!(
          %{
            title: "Vote night",
            venue_id: venue_fixture(ctx.guild).id,
            dates: [Date.add(Date.utc_today(), 5), Date.add(Date.utc_today(), 6)],
            start_time: ~T[19:00:00],
            end_time: ~T[23:00:00]
          },
          actor: ctx.host,
          tenant: ctx.guild
        )

      assert {:error, %Ash.Error.Invalid{} = error} =
               join(ctx, session, member_fixture(ctx.guild))

      assert ErrorText.from(error) == "Session has no day yet."
    end

    test "is refused for a session that's off or over, even to someone going", ctx do
      user = member_fixture(ctx.guild)

      [cancelled, completed, ended] =
        for _ <- 1..3 do
          session = session_fixture(ctx.guild, ctx.host)
          {:ok, _} = join(ctx, session, user)
          session
        end

      Scheduling.cancel_session!(cancelled, tenant: ctx.guild, authorize?: false)
      Scheduling.complete_session!(completed, tenant: ctx.guild, authorize?: false)
      TableTime.TimeTravel.ended(ended, 1)

      for {session, text} <- [{cancelled, "cancelled"}, {completed, "completed"}, {ended, "over"}] do
        assert {:error, %Ash.Error.Invalid{} = error} = join(ctx, session, user)
        assert Exception.message(error) =~ "session is #{text}"
      end
    end

    test "a session from another guild can't be joined", ctx do
      other = guild_fixture()
      session = session_fixture(other, member_fixture(other))

      assert {:error, %Ash.Error.Invalid{}} = join(ctx, session, member_fixture(ctx.guild))
    end

    test "marks the session for a Discord sync", ctx do
      session = session_fixture(ctx.guild, ctx.host)

      session =
        session
        |> Ash.Changeset.for_update(:mark_synced, %{version: session.sync_version},
          tenant: ctx.guild,
          authorize?: false
        )
        |> Ash.update!()

      {:ok, _} = join(ctx, session, member_fixture(ctx.guild))

      assert Scheduling.get_session!(session.id,
               tenant: ctx.guild,
               authorize?: false,
               load: [:needs_discord_sync?]
             ).needs_discord_sync?
    end
  end

  describe "interest" do
    test "is separate from going and doesn't count toward capacity", ctx do
      session = session_fixture(ctx.guild, ctx.host, %{capacity: 1})
      watcher = member_fixture(ctx.guild)

      {:ok, interest} =
        Scheduling.mark_interested(session.id,
          actor: watcher,
          tenant: ctx.guild,
          authorize?: false
        )

      {:ok, _} =
        Scheduling.mark_interested(session.id,
          actor: watcher,
          tenant: ctx.guild,
          authorize?: false
        )

      assert {:ok, _} = join(ctx, session, member_fixture(ctx.guild))
      assert %{going_count: 1, interested_count: 1} = counts(ctx, session)

      :ok = Scheduling.unmark_interested(interest, tenant: ctx.guild, authorize?: false)
      assert %{interested_count: 0} = counts(ctx, session)
    end
  end

  test "going? and interested? are per actor", ctx do
    session = session_fixture(ctx.guild, ctx.host)
    goer = member_fixture(ctx.guild)
    {:ok, _} = join(ctx, session, goer)

    load = fn actor ->
      Ash.load!(session, [:going?, :interested?],
        actor: actor,
        tenant: ctx.guild,
        authorize?: false
      )
    end

    assert %{going?: true, interested?: false} = load.(goer)
    assert %{going?: false} = load.(ctx.host)
  end
end
