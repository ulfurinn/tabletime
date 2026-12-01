defmodule TableTimeWeb.UserLive.Settings do
  @moduledoc """
  The user's own settings: a personal time zone (only for people who play in
  several cities) and their calendar feed link, with a secret in it that they
  can replace.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Accounts
  alias TableTime.Accounts.User
  alias TableTime.TimeZones
  alias TableTimeWeb.FeedComponents
  alias TableTimeWeb.Links

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    guilds = TableTime.Scheduling.list_guilds!(actor: user)

    {:ok,
     socket
     |> assign(page_title: "Your settings", guilds: guilds, timezones: TimeZones.all())
     |> assign_user(Accounts.get_user!(user.id, actor: user))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} guilds={@guilds}>
      <.header>Your settings</.header>

      <.form for={@form} id="user-settings-form" phx-change="validate" phx-submit="save">
        <.input
          field={@form[:timezone]}
          type="select"
          label="Show times in"
          prompt="Each session's own time zone"
          options={@timezones}
        />
        <.button variant="primary" id="save-user-settings">Save</.button>
      </.form>

      <section id="calendar-feed">
        <h2>Calendar feed</h2>
        <p>
          Subscribe to this link in your calendar app to see the sessions you're hosting or going to,
          across all your servers. Keep it to yourself: anyone with the link can see them.
        </p>
        <FeedComponents.feed_links id="feed" links={@feed} />
        <p>
          Add <code>?interested=1</code> to the link to see the sessions you're interested in, too.
        </p>
        <.button
          phx-click="rotate"
          id="rotate-feed"
          data-confirm="Replace the link? Your calendars have to subscribe again."
        >
          Replace the link
        </.button>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    {:noreply, assign(socket, form: AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("save", %{"user" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Settings saved.")
         |> assign(current_user: user)
         |> assign_user(user)}

      {:error, form} ->
        {:noreply, assign(socket, form: form)}
    end
  end

  def handle_event("rotate", _params, socket) do
    user =
      Accounts.rotate_user_ics_token!(socket.assigns.user, actor: socket.assigns.current_user)

    {:noreply,
     socket
     |> put_flash(:info, "The old link no longer works. Update your calendar with the new one.")
     |> assign_user(user)}
  end

  defp assign_user(socket, %User{} = user) do
    form =
      AshPhoenix.Form.for_update(user, :set_timezone,
        as: "user",
        actor: socket.assigns.current_user
      )

    assign(socket,
      user: user,
      form: to_form(form),
      feed: Links.user_feed(user)
    )
  end
end
