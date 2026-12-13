defmodule TableTimeWeb.SessionLive.Poll do
  @moduledoc """
  The vote on a session's day, as `SessionLive.Show` shows it: each day with
  its time, its votes and who cast them, the viewer's own vote as a toggle,
  and for the organiser, buttons to decide on a day or cancel the poll.
  """

  use TableTimeWeb, :html

  alias TableTimeWeb.PollFormat
  alias TableTimeWeb.TimeFormat

  @doc "What to load on a poll for `poll/1`."
  def loads,
    do: [options: [:starts_at, :ends_at, :started?, :vote_count, votes: [user: [:display_name]]]]

  attr :poll, :map, required: true
  attr :session, :map, required: true
  attr :user, :map, required: true
  attr :can_decide?, :boolean, required: true

  def poll(assigns) do
    ~H"""
    <section id="date-poll" class="date-poll flow">
      <h3>Which day?</h3>
      <p class="meta">
        Vote for every day you can make. Voting closes <time datetime={
          DateTime.to_iso8601(@poll.closes_at)
        }>
          {closes(@poll, @session, @user)}
        </time>.
      </p>
      <ol class="poll-options">
        <li
          :for={option <- @poll.options}
          id={"poll-option-#{option.id}"}
          class={["poll-option", voted?(option, @user) && "voted"]}
        >
          <div class="poll-day">
            <time datetime={DateTime.to_iso8601(option.starts_at)}>
              {TimeFormat.range(times(option, @session), @user)}
            </time>
            <span class="votes">{PollFormat.votes(option.vote_count)}</span>
            <span :if={option.votes != []} class="voters">
              · {Enum.map_join(option.votes, ", ", & &1.user.display_name)}
            </span>
          </div>
          <div class="poll-actions">
            <.button
              phx-click="vote"
              phx-value-id={option.id}
              id={"vote-#{option.id}"}
              aria-pressed={to_string(voted?(option, @user))}
              disabled={option.started?}
            >
              {if voted?(option, @user), do: "Take my vote back", else: "I can make it"}
            </.button>
            <.button
              :if={@can_decide? and not option.started?}
              phx-click="decide"
              phx-value-id={option.id}
              id={"decide-#{option.id}"}
            >
              Decide on this day
            </.button>
          </div>
        </li>
      </ol>
      <%!-- A tentative session has no day to fall back on: the domain refuses. --%>
      <.button
        :if={@can_decide? and not @session.tentative?}
        phx-click="cancel_poll"
        id="cancel-poll"
      >
        Cancel poll
      </.button>
    </section>
    """
  end

  defp times(option, session),
    do: %{starts_at: option.starts_at, ends_at: option.ends_at, timezone: session.timezone}

  defp closes(poll, session, user) do
    poll.closes_at
    |> DateTime.shift_zone!(TimeFormat.zone_for(session, user))
    |> Calendar.strftime("%a %-d %b, %H:%M")
  end

  defp voted?(option, user), do: Enum.any?(option.votes, &(&1.user_id == user.id))
end
