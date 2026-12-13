defmodule TableTimeWeb.SessionLive.Show do
  @moduledoc """
  One session: the details, who's going, join/leave, and for the host or a
  moderator, edit and cancel. Cancelling asks for confirmation on the page,
  with the late-change warning when it applies.

  While its day is being voted on, it shows the poll (`SessionLive.Poll`),
  with voting for everyone and deciding or cancelling for the organiser.
  Votes and decisions, from here or Discord, arrive on the same PubSub topic
  as the session's own changes.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning
  alias TableTimeWeb.PollFormat
  alias TableTimeWeb.SessionLive.Components
  alias TableTimeWeb.SessionLive.Poll

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        TableTime.PubSub,
        Scheduling.topic(socket.assigns.current_guild, :sessions)
      )
    end

    case load(socket, id) do
      {:ok, session} ->
        {:ok, socket |> assign(confirm_cancel?: false) |> assign_session(session)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "Session not found.")
         |> push_navigate(to: ~p"/g/#{socket.assigns.current_guild.id}")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      current_guild={@current_guild}
      guilds={@guilds}
      moderator?={@moderator?}
    >
      <article id="session" class="session-detail">
        <Components.summary session={@session} guild={@current_guild} user={@current_user} />

        <p :if={@session.venue.address} class="address">{@session.venue.address}</p>
        <p :if={@session.description} class="description">{@session.description}</p>

        <section :if={@session.planned_games != []} id="planned-games">
          <h3>Planned games</h3>
          <ul>
            <li :for={game <- @session.planned_games}>{game}</li>
          </ul>
        </section>

        <Poll.poll
          :if={@poll}
          poll={@poll}
          session={@session}
          user={@current_user}
          can_decide?={@can_decide?}
        />

        <Components.participation session={@session} />

        <.button
          :if={
            @session.status == :scheduled and is_nil(@session.host_id) and
              DateTime.after?(@session.ends_at, DateTime.utc_now())
          }
          phx-click="claim_host"
          id="claim-host"
        >
          Host this
        </.button>

        <section id="going">
          <h3>Going</h3>
          <p :if={@session.participants == []}>No one yet.</p>
          <ul>
            <li :for={participant <- @session.participants}>{participant.user.display_name}</li>
          </ul>
        </section>

        <div :if={@can_edit?} class="session-actions">
          <%!-- A session with no day yet is given one by its poll, not by an
               edit; one whose poll decided nothing can be given one either way. --%>
          <.button
            :if={not (@session.tentative? and @session.day_pending?)}
            navigate={~p"/g/#{@current_guild.id}/sessions/#{@session.id}/edit"}
            id="edit-session"
          >
            Edit
          </.button>
          <.button
            :if={@can_open_poll?}
            navigate={~p"/g/#{@current_guild.id}/sessions/#{@session.id}/poll"}
            id="open-poll"
          >
            Let people vote on the day
          </.button>
          <.button :if={not @confirm_cancel?} phx-click="cancel" id="cancel-session">
            Cancel session
          </.button>
        </div>

        <p :if={@edit_series?} id="series-note">
          One of the nights of <.link navigate={
            ~p"/g/#{@current_guild.id}/series/#{@session.series_id}"
          }>a series</.link>.
          <.link navigate={series_edit_path(@current_guild, @session)} id="edit-series-from">
            Edit this and following nights
          </.link>
        </p>

        <div :if={@confirm_cancel?} id="confirm-cancel" class="confirm flow" role="alertdialog">
          <p>Cancel “{@session.title}”? Everyone going will be told.</p>
          <p :if={@late?} class="warning" id="late-warning">
            {LateWarning.text()}
          </p>
          <.button phx-click="confirm_cancel" variant="primary" id="confirm-cancel-button">
            Yes, cancel it
          </.button>
          <.button phx-click="keep" id="keep-session">Keep it</.button>
        </div>
      </article>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("join", %{"id" => id}, socket), do: socket |> Components.join(id) |> reload()
  def handle_event("leave", %{"id" => id}, socket), do: socket |> Components.leave(id) |> reload()

  def handle_event("claim_host", _params, socket) do
    %{session: session, current_user: user, current_guild: guild} = socket.assigns

    socket =
      case Scheduling.claim_host(session, actor: user, tenant: guild) do
        {:ok, _} -> put_flash(socket, :info, "You're hosting.")
        {:error, _} -> put_flash(socket, :error, "Someone is hosting it already.")
      end

    reload(socket)
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, confirm_cancel?: true)}

  def handle_event("keep", _params, socket),
    do: {:noreply, assign(socket, confirm_cancel?: false)}

  def handle_event("confirm_cancel", _params, socket) do
    %{session: session, current_user: user, current_guild: guild} = socket.assigns

    case Scheduling.cancel_session(session, actor: user, tenant: guild) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Session cancelled.")
         |> push_navigate(to: ~p"/g/#{guild.id}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Couldn't cancel: #{Exception.message(error)}")}
    end
  end

  def handle_event("vote", %{"id" => option_id}, socket) do
    %{current_user: user, current_guild: guild} = socket.assigns

    socket =
      case Scheduling.toggle_day_vote(option_id, actor: user, tenant: guild) do
        {:ok, _} ->
          socket

        {:error, error} ->
          put_flash(socket, :error, "Couldn't vote: #{Components.message(error)}")
      end

    reload(socket)
  end

  def handle_event("decide", %{"id" => option_id}, socket) do
    %{poll: poll, current_user: user, current_guild: guild} = socket.assigns

    socket =
      case Scheduling.decide_date_poll(poll, %{option_id: option_id},
             actor: user,
             tenant: guild,
             load: [:decided_option]
           ) do
        {:ok, %{decided_option: nil}} ->
          put_flash(socket, :info, "No day was left, so the poll is cancelled.")

        {:ok, %{decided_option: option}} ->
          put_flash(socket, :info, "Decided on #{PollFormat.day(option.date)}.")

        {:error, error} ->
          put_flash(socket, :error, "Couldn't decide: #{Components.message(error)}")
      end

    reload(socket)
  end

  def handle_event("cancel_poll", _params, socket) do
    %{poll: poll, current_user: user, current_guild: guild} = socket.assigns

    socket =
      case Scheduling.cancel_date_poll(poll, actor: user, tenant: guild) do
        {:ok, _} ->
          put_flash(socket, :info, "Poll cancelled.")

        {:error, error} ->
          put_flash(socket, :error, "Couldn't cancel the poll: #{Components.message(error)}")
      end

    reload(socket)
  end

  @impl true
  def handle_info(%Ash.Notifier.Notification{}, socket), do: reload(socket)

  defp reload(socket) do
    case load(socket, socket.assigns.session.id) do
      {:ok, session} -> {:noreply, assign_session(socket, session)}
      {:error, _} -> {:noreply, socket}
    end
  end

  defp load(socket, id) do
    Scheduling.get_session(id,
      actor: socket.assigns.current_user,
      tenant: socket.assigns.current_guild,
      load: Components.session_loads() ++ [:series, participants: [user: [:display_name]]]
    )
  end

  defp assign_session(socket, session) do
    %{current_user: user, current_guild: guild} = socket.assigns
    can_edit? = session.status == :scheduled and Ash.can?({session, :update}, user, tenant: guild)
    poll = load_poll(session, user, guild)

    assign(socket,
      session: session,
      page_title: session.title,
      can_edit?: can_edit?,
      poll: poll,
      can_decide?: poll != nil and Ash.can?({poll, :decide}, user, tenant: guild),
      can_open_poll?:
        can_edit? and not session.day_pending? and
          DateTime.after?(session.starts_at, DateTime.utc_now()),
      late?: Scheduling.within_late_window?(session.starts_at, guild),
      edit_series?: edit_series?(session, user, guild)
    )
  end

  # Only a session whose day is being voted on has an open poll.
  defp load_poll(%{day_pending?: false}, _user, _guild), do: nil

  defp load_poll(session, user, guild) do
    Scheduling.get_open_poll!(session.id,
      actor: user,
      tenant: guild,
      not_found_error?: false,
      load: Poll.loads()
    )
  end

  defp edit_series?(%{series: %{status: status} = series}, user, guild)
       when status != :ended,
       do: Ash.can?({series, :update}, user, tenant: guild)

  defp edit_series?(_session, _user, _guild), do: false

  defp series_edit_path(guild, session),
    do:
      ~p"/g/#{guild.id}/series/#{session.series_id}/edit?from=#{Date.to_iso8601(session.occurrence_date)}"
end
