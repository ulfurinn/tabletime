defmodule TableTime.Scheduling.EventLookupTest do
  use TableTime.DataCase, async: true

  import TableTime.Fixtures

  alias TableTime.Scheduling
  alias TableTime.Scheduling.EventPrompt
  alias TableTime.Scheduling.PromptList

  setup do
    guild = guild_fixture()
    %{guild: guild, opts: [tenant: guild, authorize?: false]}
  end

  describe "a Discord event's session" do
    setup %{guild: guild} do
      session = session_fixture(guild, member_fixture(guild))
      %{session: Ash.Seed.update!(session, %{discord_event_id: 900})}
    end

    test "is found by the event's ID", %{session: %{id: id}, opts: opts} do
      assert %{id: ^id} = Scheduling.get_session_for_event!(900, opts)
      assert %{id: ^id} = Scheduling.get_scheduled_session_for_event!(900, opts)
    end

    test "is only found as a scheduled one until it's cancelled", ctx do
      Scheduling.cancel_session!(ctx.session, ctx.opts)

      assert Scheduling.get_session_for_event!(900, ctx.opts)
      assert Scheduling.get_scheduled_session_for_event!(900, ctx.opts) == nil
    end

    test "is nil for another event, and in another guild", %{opts: opts} do
      elsewhere = [tenant: guild_fixture(), authorize?: false]

      for {event_id, opts} <- [{901, opts}, {900, elsewhere}] do
        assert Scheduling.get_session_for_event!(event_id, opts) == nil
        assert Scheduling.get_scheduled_session_for_event!(event_id, opts) == nil
      end
    end
  end

  test "an event's prompt is pending until its status is final", %{guild: guild, opts: opts} do
    assert Scheduling.get_pending_prompt_for_event!(900, opts) == nil

    prompt = Ash.Seed.seed!(EventPrompt, %{guild_id: guild.id, discord_event_id: 900})

    for status <- [:waiting, :open, :adopting] do
      Ash.Seed.update!(prompt, %{status: status})
      assert Scheduling.get_pending_prompt_for_event!(900, opts).id == prompt.id
    end

    for status <- [:adopted, :dismissed, :closed] do
      Ash.Seed.update!(prompt, %{status: status})
      assert Scheduling.get_pending_prompt_for_event!(900, opts) == nil
    end
  end

  test "one open list is picked, however many there are", %{guild: guild, opts: opts} do
    Ash.Seed.seed!(PromptList, %{guild_id: guild.id, status: :done})
    assert Scheduling.get_open_prompt_list!(opts) == nil

    lists = for _ <- 1..2, do: Ash.Seed.seed!(PromptList, %{guild_id: guild.id})
    assert Scheduling.get_open_prompt_list!(opts).id in Enum.map(lists, & &1.id)
  end
end
