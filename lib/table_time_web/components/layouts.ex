defmodule TableTimeWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use TableTimeWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="app-header">
      <a href="/">TableTime</a>
    </header>

    <main class="app-main">
      {render_slot(@inner_block)}
    </main>

    <.flash_group flash={@flash} />
    <.connection_status />
    """
  end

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
