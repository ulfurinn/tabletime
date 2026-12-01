defmodule TableTime.Scheduling.SessionTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling

  setup do
    guild = guild_fixture(%{default_timezone: "Europe/Stockholm"})
    host = member_fixture(guild)
    %{guild: guild, host: host, venue: venue_fixture(guild)}
  end

  defp create(guild, host, attrs) do
    Scheduling.create_session(attrs, actor: host, tenant: guild, authorize?: false)
  end

  defp attrs(venue, overrides \\ %{}) do
    Enum.into(overrides, %{
      title: "Game night",
      venue_id: venue.id,
      starts_at_local: local_in(7, 18),
      ends_at_local: local_in(7, 23)
    })
  end

  describe "create" do
    test "makes the actor the host and defaults to the guild's time zone", ctx do
      {:ok, session} = create(ctx.guild, ctx.host, attrs(ctx.venue))

      assert session.host_id == ctx.host.id
      assert session.guild_id == ctx.guild.id
      assert session.timezone == "Europe/Stockholm"
    end

    test "limits the capacity", ctx do
      assert {:ok, _} = create(ctx.guild, ctx.host, attrs(ctx.venue, %{capacity: 10_000}))

      for capacity <- [0, 10_001] do
        assert {:error, %Ash.Error.Invalid{} = error} =
                 create(ctx.guild, ctx.host, attrs(ctx.venue, %{capacity: capacity}))

        assert Exception.message(error) =~ "capacity"
      end
    end

    test "stores wall-clock times as UTC in the session's zone", ctx do
      {:ok, session} =
        create(
          ctx.guild,
          ctx.host,
          attrs(ctx.venue, %{
            starts_at_local: ~N[2030-01-15 19:00:00],
            ends_at_local: ~N[2030-01-15 23:00:00]
          })
        )

      assert session.starts_at == ~U[2030-01-15 18:00:00Z]
      assert session.ends_at == ~U[2030-01-15 22:00:00Z]
    end

    test "an explicit time zone overrides the guild's", ctx do
      {:ok, session} =
        create(
          ctx.guild,
          ctx.host,
          attrs(ctx.venue, %{
            timezone: "America/New_York",
            starts_at_local: ~N[2030-01-15 19:00:00],
            ends_at_local: ~N[2030-01-15 23:00:00]
          })
        )

      assert session.timezone == "America/New_York"
      assert session.starts_at == ~U[2030-01-16 00:00:00Z]
    end

    test "a time in the DST gap moves past it", ctx do
      {:ok, session} =
        create(
          ctx.guild,
          ctx.host,
          attrs(ctx.venue, %{
            starts_at_local: ~N[2030-03-31 02:30:00],
            ends_at_local: ~N[2030-03-31 06:00:00]
          })
        )

      assert session.starts_at == ~U[2030-03-31 01:00:00Z]
    end

    test "refuses an unknown time zone", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               create(ctx.guild, ctx.host, attrs(ctx.venue, %{timezone: "Nowhere/Land"}))
    end

    test "refuses an end before the start", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               create(ctx.guild, ctx.host, attrs(ctx.venue, %{ends_at_local: local_in(7, 17)}))
    end

    test "refuses a start in the past", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               create(
                 ctx.guild,
                 ctx.host,
                 attrs(ctx.venue, %{
                   starts_at_local: local_in(-1, 18),
                   ends_at_local: local_in(-1, 23)
                 })
               )
    end

    test "reports time errors on the wall-clock arguments", ctx do
      {:error, %Ash.Error.Invalid{errors: errors}} =
        create(ctx.guild, ctx.host, attrs(ctx.venue, %{ends_at_local: local_in(7, 17)}))

      assert [%{field: :ends_at_local, message: "must be after the start"}] = errors
    end

    test "keeps times to the minute", ctx do
      {:ok, session} =
        create(
          ctx.guild,
          ctx.host,
          attrs(ctx.venue, %{
            starts_at_local: ~N[2030-01-15 19:00:42],
            ends_at_local: ~N[2030-01-15 23:00:00]
          })
        )

      assert session.starts_at == ~U[2030-01-15 18:00:00Z]
    end

    test "refuses a venue from another guild", ctx do
      foreign_venue = venue_fixture(guild_fixture())

      assert {:error, _} = create(ctx.guild, ctx.host, attrs(foreign_venue))
    end
  end

  describe "update" do
    test "changing the time zone keeps the wall-clock times", ctx do
      {:ok, session} =
        create(
          ctx.guild,
          ctx.host,
          attrs(ctx.venue, %{
            starts_at_local: ~N[2030-01-15 19:00:00],
            ends_at_local: ~N[2030-01-15 23:00:00]
          })
        )

      updated =
        Scheduling.update_session!(session, %{timezone: "Europe/London"},
          tenant: ctx.guild,
          authorize?: false
        )

      assert updated.starts_at == ~U[2030-01-15 19:00:00Z]
      assert updated.ends_at == ~U[2030-01-15 23:00:00Z]
    end

    test "resubmitting the stored wall-clock times isn't a change", ctx do
      session = session_fixture(ctx.guild, ctx.host)
      local = &(&1 |> DateTime.shift_zone!(session.timezone) |> DateTime.to_naive())

      changeset =
        Ash.Changeset.for_update(
          session,
          :update,
          %{starts_at_local: local.(session.starts_at), ends_at_local: local.(session.ends_at)},
          tenant: ctx.guild,
          authorize?: false
        )

      refute Ash.Changeset.changing_attribute?(changeset, :starts_at)
      refute Ash.Changeset.changing_attribute?(changeset, :ends_at)
    end

    test "changing only the start keeps the stored end", ctx do
      session = session_fixture(ctx.guild, ctx.host)

      updated =
        Scheduling.update_session!(session, %{starts_at_local: local_in(7, 17)},
          tenant: ctx.guild,
          authorize?: false
        )

      assert DateTime.compare(updated.starts_at, session.starts_at) == :lt
      assert updated.ends_at == session.ends_at
    end
  end

  describe "tenant isolation" do
    test "a guild sees only its own sessions", ctx do
      ours = session_fixture(ctx.guild, ctx.host)
      other = guild_fixture()
      session_fixture(other, member_fixture(other))

      assert [%{id: id}] = Scheduling.list_sessions!(tenant: ctx.guild, authorize?: false)
      assert id == ours.id
    end

    test "a session can't be fetched through another guild", ctx do
      session = session_fixture(ctx.guild, ctx.host)

      assert {:error, %Ash.Error.Invalid{}} =
               Scheduling.get_session(session.id, tenant: guild_fixture(), authorize?: false)
    end

    test "reading without a tenant is an error" do
      assert {:error, %Ash.Error.Invalid{}} = Scheduling.list_sessions(authorize?: false)
    end
  end
end
