defmodule TableTimeWeb.SeriesLive.Index do
  @moduledoc """
  A guild's series: recurring nights that Table Time keeps booked a few
  weeks ahead. Stays live over PubSub, like the sessions page.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence
  alias TableTimeWeb.TimeFormat

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        TableTime.PubSub,
        Scheduling.topic(socket.assigns.current_guild, :series)
      )
    end

    {:ok, socket |> assign(page_title: "Series") |> load_series()}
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
        Series
        <:subtitle>Recurring nights, booked a few weeks ahead.</:subtitle>
        <:actions>
          <.button
            navigate={~p"/g/#{@current_guild.id}/series/new"}
            variant="primary"
            id="new-series"
          >
            Start a series
          </.button>
        </:actions>
      </.header>

      <ol id="series-list" class="session-list" phx-update="stream">
        <li class="empty" id="series-empty">No series yet.</li>
        <li :for={{dom_id, series} <- @streams.series} id={dom_id} class="session-card flow">
          <h2>
            <.link navigate={~p"/g/#{@current_guild.id}/series/#{series.id}"}>{series.title}</.link>
            <span :if={series.status != :active} class="badge">{series.status}</span>
          </h2>
          <p class="meta">
            {Recurrence.describe(series.recurrence)}
            <span :if={series.next_night_at}>
              · next
              <time datetime={DateTime.to_iso8601(series.next_night_at)}>
                {TimeFormat.range(next_night(series), @current_user)}
              </time>
            </span>
          </p>
        </li>
      </ol>
    </Layouts.app>
    """
  end

  @impl true
  def handle_info(%Ash.Notifier.Notification{}, socket), do: {:noreply, load_series(socket)}

  # Enough of a session for `TimeFormat.range/2`.
  defp next_night(series) do
    %{
      starts_at: series.next_night_at,
      ends_at: DateTime.add(series.next_night_at, series.duration_minutes, :minute),
      timezone: series.timezone
    }
  end

  defp load_series(socket) do
    series =
      Scheduling.list_series!(
        actor: socket.assigns.current_user,
        tenant: socket.assigns.current_guild,
        load: [:next_night_at]
      )

    stream(socket, :series, series, reset: true)
  end
end
