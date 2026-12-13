defmodule TableTimeWeb.SessionLive.Components do
  @moduledoc """
  Pieces shared by the session pages: the summary card, the join/leave
  controls, and the join/leave event handling.
  """

  use TableTimeWeb, :html

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTimeWeb.TimeFormat

  @doc "What to load on sessions for these components."
  def session_loads do
    [
      :going_count,
      :interested_count,
      :going?,
      :day_pending?,
      venue: [:name, :address],
      host: [:display_name]
    ]
  end

  attr :session, :map, required: true
  attr :guild, :map, required: true
  attr :user, :map, required: true

  def summary(assigns) do
    ~H"""
    <div class="session-summary">
      <h2>
        <.link navigate={~p"/g/#{@guild.id}/sessions/#{@session.id}"}>{@session.title}</.link>
        <span :if={@session.status != :scheduled} class="badge">{@session.status}</span>
      </h2>
      <p class="meta">
        <%= cond do %>
          <% @session.tentative? and @session.day_pending? -> %>
            <span class="pending-day">Day to be decided</span>
          <% @session.tentative? -> %>
            <span class="pending-day">No day was decided</span>
          <% true -> %>
            <time datetime={DateTime.to_iso8601(@session.starts_at)}>
              {TimeFormat.range(@session, @user)}
            </time>
            <span :if={@session.day_pending?} class="pending-day">(day being voted on)</span>
        <% end %>
        · {@session.venue.name} ·
        <%= if @session.host do %>
          hosted by {@session.host.display_name}
        <% else %>
          <span class="needs-host">needs a host</span>
        <% end %>
      </p>
    </div>
    """
  end

  attr :session, :map, required: true

  def participation(assigns) do
    ~H"""
    <div class="participation">
      <span class="counts">
        {@session.going_count}{if @session.capacity, do: "/#{@session.capacity}"} going
        <span :if={@session.interested_count > 0}>· {@session.interested_count} interested</span>
      </span>
      <%= cond do %>
        <% @session.status != :scheduled -> %>
        <% @session.tentative? -> %>
          <%!-- Nobody can join before the session has a day. --%>
        <% @session.going? -> %>
          <.button phx-click="leave" phx-value-id={@session.id} id={"leave-#{@session.id}"}>
            Leave
          </.button>
        <% @session.capacity && @session.going_count >= @session.capacity -> %>
          <span class="full">Full</span>
        <% true -> %>
          <.button
            phx-click="join"
            phx-value-id={@session.id}
            variant="primary"
            id={"join-#{@session.id}"}
          >
            Join
          </.button>
      <% end %>
    </div>
    """
  end

  @doc "Joins the session `id` as the current user, flashing any refusal."
  def join(socket, id) do
    case Scheduling.join_session(id,
           actor: socket.assigns.current_user,
           tenant: socket.assigns.current_guild
         ) do
      {:ok, _} ->
        socket

      {:error, error} ->
        Phoenix.LiveView.put_flash(socket, :error, "Couldn't join: #{message(error)}")
    end
  end

  @doc "Leaves the session `id` as the current user."
  def leave(socket, id) do
    user = socket.assigns.current_user
    opts = [actor: user, tenant: socket.assigns.current_guild]
    user_id = user.id

    Scheduling.Participant
    |> Ash.Query.filter(session_id == ^id and user_id == ^user_id)
    |> Ash.read_one!(opts)
    |> case do
      nil -> socket
      participant -> tap(socket, fn _ -> Scheduling.leave_session!(participant, opts) end)
    end
  end

  @doc "An action's error as a flash message shows it."
  def message(%Ash.Error.Invalid{errors: errors}),
    do: Enum.map_join(errors, ", ", &Exception.message/1)

  def message(error), do: Exception.message(error)
end
