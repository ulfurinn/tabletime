defmodule TableTimeWeb.GuildLive.Settings do
  @moduledoc """
  A guild's settings, for moderators: the default time zone (which
  `/tabletime-setup` asks for too), the late-change window, how many nights
  of each series are on Discord, when to ask for a host, and replacing the
  link of the calendar feed.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.TimeZones
  alias TableTimeWeb.FeedComponents
  alias TableTimeWeb.Links

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(_params, _session, socket) do
    %{current_guild: guild, moderator?: moderator?} = socket.assigns

    if moderator? do
      {:ok,
       socket
       |> assign(page_title: "Settings", timezones: TimeZones.all())
       |> assign_guild(guild)}
    else
      {:ok,
       socket
       |> put_flash(:error, "Only members who manage events can change settings.")
       |> push_navigate(to: ~p"/g/#{guild.id}")}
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
      <.header>
        Settings for {@current_guild.name}
      </.header>

      <.form for={@form} id="guild-settings-form" phx-change="validate" phx-submit="save">
        <.input
          field={@form[:default_timezone]}
          type="select"
          label="Time zone (sessions use it unless they say otherwise)"
          options={@timezones}
        />
        <.input
          field={@form[:late_change_window_hours]}
          type="number"
          min="0"
          label="Late-change window, in hours before the start"
        />
        <.input
          field={@form[:series_discord_lookahead]}
          type="number"
          min="1"
          max="10"
          label="Nights of each series shown on Discord"
        />
        <.input
          field={@form[:nudge_days_before]}
          type="number"
          min="1"
          max="14"
          label="Ask for a host this many days before a night"
        />
        <.button variant="primary" id="save-settings">Save</.button>
      </.form>

      <section id="calendar-feed">
        <h2>Calendar feed</h2>
        <p>
          Every member sees this link on the sessions page, and anyone with it can see the server's
          sessions, even after leaving. Replacing it shuts everyone out until they subscribe again.
        </p>
        <FeedComponents.feed_links id="server-feed" links={@feed} />
        <.button
          phx-click="rotate"
          id="rotate-server-feed"
          data-confirm="Replace the link? Everyone has to subscribe again."
        >
          Replace the link
        </.button>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"guild" => params}, socket) do
    {:noreply, assign(socket, form: AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("save", %{"guild" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, guild} ->
        # The form's record may be older than the feed link.
        guild = Scheduling.get_guild!(guild.id, actor: socket.assigns.current_user)
        {:noreply, socket |> put_flash(:info, "Settings saved.") |> assign_guild(guild)}

      {:error, form} ->
        {:noreply, assign(socket, form: form)}
    end
  end

  def handle_event("rotate", _params, socket) do
    %{current_guild: guild, current_user: user} = socket.assigns

    case Scheduling.rotate_guild_ics_token(guild, actor: user) do
      {:ok, guild} ->
        {:noreply,
         socket
         |> put_flash(:info, "The old link no longer works. Everyone has to subscribe again.")
         # Not the form, which may hold unsaved changes.
         |> assign(current_guild: guild, feed: Links.guild_feed(guild))}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Couldn't replace the link.")}
    end
  end

  defp assign_guild(socket, guild) do
    form =
      AshPhoenix.Form.for_update(guild, :update_settings,
        as: "guild",
        actor: socket.assigns.current_user
      )

    assign(socket, current_guild: guild, form: to_form(form), feed: Links.guild_feed(guild))
  end
end
