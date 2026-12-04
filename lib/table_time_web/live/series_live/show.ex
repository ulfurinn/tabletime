defmodule TableTimeWeb.SeriesLive.Show do
  @moduledoc """
  One series: its rule and details, its upcoming nights (each an ordinary
  session page), and for the owner or a moderator, edit, pause, resume and
  end. Ending asks first, on the page.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Recurrence
  alias TableTimeWeb.SessionLive.Components

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    guild = socket.assigns.current_guild

    if connected?(socket) do
      for kind <- [:series, :sessions],
          do: Phoenix.PubSub.subscribe(TableTime.PubSub, Scheduling.topic(guild, kind))
    end

    case load(socket, id) do
      {:ok, series} ->
        {:ok, socket |> assign(confirm_end?: false) |> assign_series(series)}

      {:error, _} ->
        {:ok,
         socket
         |> put_flash(:error, "Series not found.")
         |> push_navigate(to: ~p"/g/#{guild.id}/series")}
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
      <article id="series" class="flow">
        <.header>
          {@series.title}
          <:subtitle>
            {Recurrence.describe(@series.recurrence)}, {Calendar.strftime(
              @series.start_time,
              "%H:%M"
            )}–{Calendar.strftime(end_time(@series), "%H:%M")} ({@series.timezone}) · {@series.venue.name}
          </:subtitle>
        </.header>

        <p id="series-status">
          {status_text(@series.status)}
          <span :if={@series.ends_on}>· until {@series.ends_on}</span>
        </p>
        <p>
          <%= if @series.default_host do %>
            Hosted by {@series.default_host.display_name} unless someone else takes a night.
          <% else %>
            Each night asks for a volunteer to host.
          <% end %>
        </p>
        <p :if={@series.description} class="description">{@series.description}</p>

        <section id="series-nights">
          <h3>Upcoming nights</h3>
          <p :if={@nights == []}>No nights booked.</p>
          <ol class="session-list">
            <li :for={night <- @nights} id={"night-#{night.id}"} class="session-card flow">
              <Components.summary session={night} guild={@current_guild} user={@current_user} />
              <Components.participation session={night} />
            </li>
          </ol>
        </section>

        <div :if={@can_edit? and @series.status != :ended} class="session-actions">
          <.button navigate={~p"/g/#{@current_guild.id}/series/#{@series.id}/edit"} id="edit-series">
            Edit
          </.button>
          <.button :if={@series.status == :active} phx-click="pause" id="pause-series">
            Pause
          </.button>
          <.button :if={@series.status == :paused} phx-click="resume" id="resume-series">
            Resume
          </.button>
          <.button :if={not @confirm_end?} phx-click="end" id="end-series">End series</.button>
        </div>

        <div :if={@confirm_end?} id="confirm-end" class="confirm flow" role="alertdialog">
          <p>
            End “{@series.title}”? Its upcoming nights are cancelled, and everyone going is told.
          </p>
          <.button phx-click="confirm_end" variant="primary" id="confirm-end-button">
            Yes, end it
          </.button>
          <.button phx-click="keep" id="keep-series">Keep it</.button>
        </div>
      </article>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("join", %{"id" => id}, socket), do: socket |> Components.join(id) |> reload()
  def handle_event("leave", %{"id" => id}, socket), do: socket |> Components.leave(id) |> reload()

  def handle_event("pause", _params, socket),
    do: act(socket, &Scheduling.pause_series/2, "Series paused.")

  def handle_event("resume", _params, socket),
    do: act(socket, &Scheduling.resume_series/2, "Series resumed.")

  def handle_event("end", _params, socket), do: {:noreply, assign(socket, confirm_end?: true)}
  def handle_event("keep", _params, socket), do: {:noreply, assign(socket, confirm_end?: false)}

  def handle_event("confirm_end", _params, socket),
    do: act(assign(socket, confirm_end?: false), &Scheduling.end_series/2, "Series ended.")

  @impl true
  def handle_info(%Ash.Notifier.Notification{}, socket), do: reload(socket)

  defp act(socket, fun, done) do
    %{series: series, current_user: user, current_guild: guild} = socket.assigns

    socket =
      case fun.(series, actor: user, tenant: guild) do
        {:ok, _} ->
          put_flash(socket, :info, done)

        {:error, error} ->
          put_flash(socket, :error, "That didn't work: #{Exception.message(error)}")
      end

    reload(socket)
  end

  defp reload(socket) do
    case load(socket, socket.assigns.series.id) do
      {:ok, series} -> {:noreply, assign_series(socket, series)}
      {:error, _} -> {:noreply, socket}
    end
  end

  defp load(socket, id) do
    Scheduling.get_series(id,
      actor: socket.assigns.current_user,
      tenant: socket.assigns.current_guild,
      load: [:venue, default_host: [:display_name]]
    )
  end

  defp assign_series(socket, series) do
    %{current_user: user, current_guild: guild} = socket.assigns

    nights =
      Scheduling.list_series_nights!(series.id,
        actor: user,
        tenant: guild,
        load: Components.session_loads()
      )

    assign(socket,
      series: series,
      nights: nights,
      page_title: series.title,
      can_edit?: Ash.can?({series, :update}, user, tenant: guild)
    )
  end

  defp end_time(series), do: Time.add(series.start_time, series.duration_minutes, :minute)

  defp status_text(:active), do: "Active"
  defp status_text(:paused), do: "Paused: no new nights are booked."
  defp status_text(:ended), do: "Ended"
end
