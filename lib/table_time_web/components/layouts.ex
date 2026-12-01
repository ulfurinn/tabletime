defmodule TableTimeWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use TableTimeWeb, :html

  alias TableTime.Discord.Install

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders the app layout: a header with the server switcher, the guild's
  pages and the user's menu, then the page.

  ## Examples

      <Layouts.app flash={@flash} current_user={@current_user}>
        <h1>Content</h1>
      </Layouts.app>

      <Layouts.app
        flash={@flash}
        current_user={@current_user}
        current_guild={@current_guild}
        guilds={@guilds}
        moderator?={@moderator?}
      >
        ...
      </Layouts.app>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_user, :map, default: nil, doc: "the signed-in user, if any"
  attr :current_guild, :map, default: nil, doc: "the guild the page belongs to, if any"
  attr :guilds, :list, default: [], doc: "the user's guilds, for the switcher"
  attr :moderator?, :boolean, default: false, doc: "whether the user moderates the guild"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="app-header">
      <nav class="app-nav" aria-label="Main">
        <.link navigate={~p"/"} class="brand">Table Time</.link>

        <details :if={@guilds != []} class="guild-switcher" id="guild-switcher">
          <summary>{if @current_guild, do: @current_guild.name, else: gettext("Servers")}</summary>
          <ul>
            <li :for={guild <- @guilds}>
              <.link
                navigate={~p"/g/#{guild.id}"}
                aria-current={@current_guild && guild.id == @current_guild.id && "page"}
              >
                {guild.name}
              </.link>
            </li>
            <li :if={url = Install.url()} class="add-server">
              <.link href={url} id="add-server">{gettext("Add to another server")}</.link>
            </li>
          </ul>
        </details>

        <ul :if={@current_guild} class="guild-nav">
          <li><.link navigate={~p"/g/#{@current_guild.id}"}>{gettext("Sessions")}</.link></li>
          <li><.link navigate={~p"/g/#{@current_guild.id}/venues"}>{gettext("Venues")}</.link></li>
          <li :if={@moderator?}>
            <.link navigate={~p"/g/#{@current_guild.id}/settings"}>{gettext("Settings")}</.link>
          </li>
        </ul>
      </nav>

      <nav class="user-nav" aria-label="Account">
        <%= if @current_user do %>
          <.link navigate={~p"/me"} id="user-menu">{display_name(@current_user)}</.link>
          <.link href={~p"/sign-out"} id="sign-out">{gettext("Sign out")}</.link>
        <% else %>
          <.link href={~p"/sign-in"} id="sign-in">{gettext("Sign in")}</.link>
        <% end %>
      </nav>
    </header>

    <main class="app-main">
      {render_slot(@inner_block)}
    </main>

    <.flash_group flash={@flash} />
    <.connection_status />
    """
  end

  defp display_name(user), do: user.global_name || user.username

  @doc """
  A small, muted notice shown while the LiveView is reconnecting.

  LiveView puts `phx-client-error` (connection lost) or `phx-server-error`
  (the view crashed and is rejoining) on its container; the stylesheet shows
  the matching notice only if that lasts past a short grace period, so brief
  blips go unnoticed.

  ## Examples

      <.connection_status />
  """
  def connection_status(assigns) do
    ~H"""
    <div class="connection-status client-error" role="status">
      <span class="spinner" aria-hidden="true"></span>
      {gettext("Reconnecting…")}
    </div>
    <div class="connection-status server-error" role="status">
      <span class="spinner" aria-hidden="true"></span>
      {gettext("Recovering…")}
    </div>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="flash-group" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
    </div>
    """
  end
end
