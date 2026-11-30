defmodule TableTime.Scheduling.PolicyTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Accounts
  alias TableTime.Scheduling

  setup do
    guild = guild_fixture()
    host = member_fixture(guild)
    member = member_fixture(guild)
    moderator = member_fixture(guild, %{manage_events?: true})
    outsider = user_fixture()
    venue = venue_fixture(guild)
    session = session_fixture(guild, host, %{venue_id: venue.id})

    %{
      guild: guild,
      host: host,
      member: member,
      moderator: moderator,
      outsider: outsider,
      venue: venue,
      session: session
    }
  end

  defp session_attrs(venue) do
    %{
      title: "Night",
      venue_id: venue.id,
      starts_at_local: local_in(3, 18),
      ends_at_local: local_in(3, 22)
    }
  end

  describe "sessions" do
    test "members can read and create; outsiders can't", ctx do
      assert [_] = Scheduling.list_sessions!(actor: ctx.member, tenant: ctx.guild)

      assert {:ok, _} =
               Scheduling.create_session(session_attrs(ctx.venue),
                 actor: ctx.member,
                 tenant: ctx.guild
               )

      # A refused read is filtered rather than an error: it returns nothing.
      assert {:ok, []} = Scheduling.list_sessions(actor: ctx.outsider, tenant: ctx.guild)

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.create_session(session_attrs(ctx.venue),
                 actor: ctx.outsider,
                 tenant: ctx.guild
               )
    end

    test "the host and moderators can update and cancel; other members can't", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.update_session(ctx.session, %{title: "Mine now"},
                 actor: ctx.member,
                 tenant: ctx.guild
               )

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.cancel_session(ctx.session, actor: ctx.member, tenant: ctx.guild)

      assert {:ok, updated} =
               Scheduling.update_session(ctx.session, %{title: "Renamed"},
                 actor: ctx.host,
                 tenant: ctx.guild
               )

      assert {:ok, _} =
               Scheduling.cancel_session(updated, actor: ctx.moderator, tenant: ctx.guild)
    end

    test "a host who left the guild can't edit", ctx do
      ctx.host
      |> Ash.load!(:guild_memberships, authorize?: false)
      |> Map.fetch!(:guild_memberships)
      |> Enum.each(&Ash.destroy!(&1, authorize?: false))

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.update_session(ctx.session, %{title: "Renamed"},
                 actor: ctx.host,
                 tenant: ctx.guild
               )
    end

    test "being a member of one guild gives nothing in another", ctx do
      other = guild_fixture()

      session_fixture(other, member_fixture(other))

      assert {:ok, []} = Scheduling.list_sessions(actor: ctx.member, tenant: other)
    end

    test "internal actions are refused to everyone", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.complete_session(ctx.session, actor: ctx.moderator, tenant: ctx.guild)
    end
  end

  describe "participants" do
    test "members join and leave themselves", ctx do
      assert {:ok, participant} =
               Scheduling.join_session(ctx.session.id, actor: ctx.member, tenant: ctx.guild)

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.leave_session(participant, actor: ctx.host, tenant: ctx.guild)

      assert :ok = Scheduling.leave_session(participant, actor: ctx.member, tenant: ctx.guild)
    end

    test "moderators can remove anyone", ctx do
      {:ok, participant} =
        Scheduling.join_session(ctx.session.id, actor: ctx.member, tenant: ctx.guild)

      assert :ok = Scheduling.leave_session(participant, actor: ctx.moderator, tenant: ctx.guild)
    end

    test "outsiders can't join", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.join_session(ctx.session.id, actor: ctx.outsider, tenant: ctx.guild)
    end

    test "counts and going? load for members", ctx do
      {:ok, _} = Scheduling.join_session(ctx.session.id, actor: ctx.member, tenant: ctx.guild)

      [session] =
        Scheduling.list_sessions!(
          actor: ctx.member,
          tenant: ctx.guild,
          load: [:going_count, :interested_count, :going?, host: [:display_name]]
        )

      assert session.going_count == 1
      assert session.going?
      assert session.host.display_name == ctx.host.username
    end
  end

  describe "interest" do
    test "members mark and unmark themselves", ctx do
      assert {:ok, interest} =
               Scheduling.mark_interested(ctx.session.id, actor: ctx.member, tenant: ctx.guild)

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.unmark_interested(interest, actor: ctx.host, tenant: ctx.guild)

      assert :ok = Scheduling.unmark_interested(interest, actor: ctx.member, tenant: ctx.guild)
    end
  end

  describe "venues" do
    test "members add venues; only moderators edit them", ctx do
      assert {:ok, venue} =
               Scheduling.create_venue(%{name: "Home"}, actor: ctx.member, tenant: ctx.guild)

      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.update_venue(venue, %{name: "My home"},
                 actor: ctx.member,
                 tenant: ctx.guild
               )

      assert {:ok, _} =
               Scheduling.update_venue(venue, %{name: "Kim's"},
                 actor: ctx.moderator,
                 tenant: ctx.guild
               )
    end
  end

  describe "guilds" do
    test "users see only their own guilds", ctx do
      _other = guild_fixture()

      assert [%{id: id}] = Ash.read!(Scheduling.Guild, actor: ctx.member)
      assert id == ctx.guild.id
    end

    test "only moderators change settings", ctx do
      assert {:error, %Ash.Error.Forbidden{}} =
               Scheduling.update_guild_settings(ctx.guild, %{late_change_window_hours: 2},
                 actor: ctx.member
               )

      assert {:ok, _} =
               Scheduling.update_guild_settings(ctx.guild, %{late_change_window_hours: 2},
                 actor: ctx.moderator
               )
    end
  end

  describe "users" do
    test "members of a shared guild see each other, but not each other's feed token", ctx do
      assert {:ok, host} = Accounts.get_user(ctx.host.id, actor: ctx.member)
      assert host.username == ctx.host.username
      assert %Ash.ForbiddenField{} = host.ics_token

      assert {:ok, %{ics_token: token}} = Accounts.get_user(ctx.host.id, actor: ctx.host)
      assert is_binary(token)

      assert {:error, _} = Accounts.get_user(ctx.host.id, actor: ctx.outsider)
    end

    test "users see only their own memberships", ctx do
      assert [%{user_id: user_id}] = Accounts.list_guild_memberships!(actor: ctx.member)
      assert user_id == ctx.member.id
    end
  end
end
