defmodule TableTimeWeb.HomeLive do
  @moduledoc """
  The landing page. Signed out: what Table Time is, and the way in. Signed
  in: the user's servers, or straight to the only one.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Discord.Install

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_optional}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    guilds = if user, do: TableTime.Scheduling.list_guilds!(actor: user), else: []

    case guilds do
      [guild] ->
        {:ok, push_navigate(socket, to: ~p"/g/#{guild.id}")}

      _ ->
        {:ok,
         assign(socket, guilds: guilds, install_url: Install.url(), page_title: "Table Time")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} guilds={@guilds}>
      <h1>Table Time</h1>

      <%= cond do %>
        <% @current_user == nil -> %>
          <p>
            Book game nights for your Discord server, and find them in Discord and in your calendar.
          </p>
          <.button href={~p"/auth/user/discord"} variant="primary" id="discord-login">
            Log in with Discord
          </.button>
        <% @guilds == [] -> %>
          <p id="no-guilds">
            Table Time isn't in any of your Discord servers yet. Once someone adds the bot to a
            server you're in, sign in again to see it here.
          </p>
          <div :if={@install_url}>
            <.button href={@install_url} variant="primary" id="install-bot">
              Add it to a server
            </.button>
            <p>You need Manage Server there. Then run <code>/tabletime-setup</code>.</p>
          </div>
        <% true -> %>
          <p>Choose a server:</p>
          <ul id="guilds">
            <li :for={guild <- @guilds} id={"guild-#{guild.id}"}>
              <.link navigate={~p"/g/#{guild.id}"}>{guild.name}</.link>
            </li>
          </ul>
      <% end %>
    </Layouts.app>
    """
  end
end
