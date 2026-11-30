defmodule TableTimeWeb.GuildLive.Settings do
  @moduledoc """
  A guild's settings, for moderators: the default time zone (until the bot's
  `/tabletime-setup` exists, this is where it's set) and the late-change
  window.
  """

  use TableTimeWeb, :live_view

  alias TableTime.TimeZones

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(_params, _session, socket) do
    %{current_guild: guild, current_user: user, moderator?: moderator?} = socket.assigns

    if moderator? do
      form = AshPhoenix.Form.for_update(guild, :update_settings, as: "guild", actor: user)

      {:ok,
       assign(socket, page_title: "Settings", form: to_form(form), timezones: TimeZones.all())}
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
        <.button variant="primary" id="save-settings">Save</.button>
      </.form>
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
        form =
          AshPhoenix.Form.for_update(guild, :update_settings,
            as: "guild",
            actor: socket.assigns.current_user
          )

        {:noreply,
         socket
         |> put_flash(:info, "Settings saved.")
         |> assign(current_guild: guild, form: to_form(form))}

      {:error, form} ->
        {:noreply, assign(socket, form: form)}
    end
  end
end
