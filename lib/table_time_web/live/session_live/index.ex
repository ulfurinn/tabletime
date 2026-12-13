defmodule TableTimeWeb.SessionLive.Index do
  @moduledoc """
  A guild's upcoming sessions, with join and leave. Stays live: any change in
  the guild (from the web or Discord) arrives over PubSub and refreshes the
  list.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTimeWeb.FeedComponents
  alias TableTimeWeb.Links
  alias TableTimeWeb.SessionLive.Components

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      for kind <- [:sessions, :feed] do
        Phoenix.PubSub.subscribe(
          TableTime.PubSub,
          Scheduling.topic(socket.assigns.current_guild, kind)
        )
      end
    end

    {:ok,
     socket
     |> assign(
       page_title: socket.assigns.current_guild.name,
       feed: Links.guild_feed(socket.assigns.current_guild)
     )
     |> load_sessions()}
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
      <.header>
        Upcoming sessions
        <:actions>
          <.button navigate={~p"/g/#{@current_guild.id}/sessions/new-poll"} id="new-poll">
            Let people vote on the day
          </.button>
          <.button
            navigate={~p"/g/#{@current_guild.id}/sessions/new"}
            variant="primary"
            id="new-session"
          >
            Book a session
          </.button>
        </:actions>
      </.header>

      <ol id="sessions" class="session-list" phx-update="stream">
        <li class="empty" id="sessions-empty">Nothing booked yet.</li>
        <li :for={{dom_id, session} <- @streams.sessions} id={dom_id} class="session-card flow">
          <Components.summary session={session} guild={@current_guild} user={@current_user} />
          <Components.participation session={session} />
        </li>
      </ol>

      <%!-- Opening it is the browser's doing, which an update would undo. --%>
      <details id="server-feed" class="feed" phx-mounted={JS.ignore_attributes("open")}>
        <summary>Calendar feed</summary>
        <div class="flow">
          <p>
            Subscribe to this link in your calendar app to see this server's sessions. Anyone with the
            link can see them, so share it only with members. Your own sessions are in the feed in <.link navigate={
              ~p"/me"
            }>your settings</.link>.
          </p>
          <FeedComponents.feed_links id="server-feed" links={@feed} />
        </div>
      </details>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("join", %{"id" => id}, socket) do
    socket |> Components.join(id) |> reply()
  end

  def handle_event("leave", %{"id" => id}, socket) do
    socket |> Components.leave(id) |> reply()
  end

  @impl true
  def handle_info(%Ash.Notifier.Notification{resource: Scheduling.Guild, data: guild}, socket) do
    {:noreply, assign(socket, feed: Links.guild_feed(guild))}
  end

  def handle_info(%Ash.Notifier.Notification{}, socket) do
    {:noreply, load_sessions(socket)}
  end

  defp reply(socket), do: {:noreply, load_sessions(socket)}

  defp load_sessions(socket) do
    sessions =
      Scheduling.list_upcoming_sessions!(
        actor: socket.assigns.current_user,
        tenant: socket.assigns.current_guild,
        load: Components.session_loads()
      )

    stream(socket, :sessions, sessions, reset: true)
  end
end
