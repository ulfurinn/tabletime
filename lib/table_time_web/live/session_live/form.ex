defmodule TableTimeWeb.SessionLive.Form do
  @moduledoc """
  Books a new session or edits one, through `AshPhoenix.Form`: the form
  wraps an Ash changeset for the `create` or `update` action, so the
  action's validations show up as field errors while typing, and submitting
  runs the action with the user as the actor.

  Times are entered as wall-clock times; the time zone defaults to the
  guild's and sits under "Advanced". On edit, a pending late change (time or
  venue, close to the start) shows a warning before saving.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning
  alias TableTime.Scheduling.Session
  alias TableTime.TimeZones
  alias TableTimeWeb.TimeFormat

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(params, _session, socket) do
    %{current_user: user, current_guild: guild} = socket.assigns
    venues = Scheduling.list_venues!(actor: user, tenant: guild, query: [sort: [name: :asc]])
    socket = assign(socket, venues: venues, timezones: TimeZones.all())

    case socket.assigns.live_action do
      :new ->
        form =
          AshPhoenix.Form.for_create(Session, :create,
            as: "session",
            actor: user,
            tenant: guild,
            transform_params: &transform_params/2
          )

        {:ok,
         assign(socket,
           page_title: "Book a session",
           session: nil,
           edit_series?: false,
           form: to_form(form),
           late?: false,
           undecided?: false
         )}

      :edit ->
        with {:ok, session} <-
               Scheduling.get_session(params["id"],
                 actor: user,
                 tenant: guild,
                 load: [:series, :day_pending?]
               ),
             true <- Ash.can?({session, :update}, user, tenant: guild) do
          form =
            AshPhoenix.Form.for_update(session, :update,
              as: "session",
              actor: user,
              tenant: guild,
              params: edit_params(session),
              transform_params: &transform_params/2
            )

          {:ok,
           assign(socket,
             page_title: "Edit #{session.title}",
             session: session,
             edit_series?:
               session.series != nil and session.series.status != :ended and
                 Ash.can?({session.series, :update}, user, tenant: guild),
             form: to_form(form),
             late?: false,
             undecided?: undecided?(session)
           )}
        else
          _ ->
            {:ok,
             socket
             |> put_flash(:error, "You can't edit that session.")
             |> push_navigate(to: ~p"/g/#{guild.id}")}
        end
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
      <.header>{@page_title}</.header>

      <p :if={@venues == []} id="no-venues">
        This server has no venues yet.
        <.link navigate={~p"/g/#{@current_guild.id}/venues"}>Add one</.link>
        first.
      </p>

      <.form for={@form} id="session-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:title]} label="Title" placeholder="Game night" />
        <.input
          field={@form[:venue_id]}
          type="select"
          label="Venue"
          prompt="Choose a venue"
          options={Enum.map(@venues, &{&1.name, &1.id})}
        />
        <p :if={@undecided?} id="undecided-day-note">
          No day was decided for this session. Give it a start and end to book it.
        </p>
        <.input field={@form[:starts_at_local]} type="datetime-local" label="Starts" />
        <.input field={@form[:ends_at_local]} type="datetime-local" label="Ends" />
        <.input
          field={@form[:capacity]}
          type="number"
          min="1"
          max="10000"
          label="Capacity (empty for no limit)"
        />
        <.input
          field={@form[:planned_games_text]}
          type="textarea"
          label="Planned games (one per line)"
        />
        <.input field={@form[:description]} type="textarea" label="Description" />

        <details class="advanced">
          <summary>Advanced</summary>
          <.input
            field={@form[:timezone]}
            type="select"
            label="Time zone"
            prompt={"Server default (#{@current_guild.default_timezone})"}
            options={@timezones}
          />
        </details>

        <p :if={@edit_series?} id="series-note">
          This changes only this night.
          <.link
            navigate={
              ~p"/g/#{@current_guild.id}/series/#{@session.series_id}/edit?from=#{Date.to_iso8601(@session.occurrence_date)}"
            }
            id="edit-series-from"
          >
            Edit this and following nights
          </.link>
          instead.
        </p>

        <p :if={@late?} class="warning" id="late-warning">{LateWarning.text()}</p>

        <.button variant="primary" id="save-session" phx-disable-with="Saving…">
          {if @session, do: "Save changes", else: "Book it"}
        </.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"session" => params}, socket) do
    form = AshPhoenix.Form.validate(socket.assigns.form, params)
    {:noreply, assign(socket, form: form, late?: late?(form))}
  end

  def handle_event("save", %{"session" => params}, socket) do
    guild = socket.assigns.current_guild

    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, session} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(socket.assigns.session, do: "Session updated.", else: "Session booked.")
         )
         |> push_navigate(to: ~p"/g/#{guild.id}/sessions/#{session.id}")}

      {:error, form} ->
        {:noreply, assign(socket, form: form, late?: late?(form))}
    end
  end

  # The textarea holds one game per line; the action takes a list.
  defp transform_params(params, _type) do
    {text, params} = Map.pop(params, "planned_games_text")

    case text do
      nil ->
        params

      text ->
        games = text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
        Map.put(params, "planned_games", games)
    end
  end

  # A tentative session with no poll deciding it holds its earliest candidate
  # day as a placeholder. Giving it times books it (`Changes.GiveDay`), so its
  # Starts and Ends start out blank: a save without them leaves it undecided.
  defp edit_params(session) do
    times =
      if undecided?(session) do
        %{}
      else
        %{
          "starts_at_local" => TimeFormat.to_local(session.starts_at, session.timezone),
          "ends_at_local" => TimeFormat.to_local(session.ends_at, session.timezone)
        }
      end

    Map.merge(times, %{
      "venue_id" => session.venue_id,
      "planned_games_text" => Enum.join(session.planned_games, "\n")
    })
  end

  defp undecided?(session), do: session.tentative? and not session.day_pending?

  # FlagLateChange runs while the changeset is built, so the form's pending
  # changeset already knows whether saving would be a late change.
  defp late?(%Phoenix.HTML.Form{source: %AshPhoenix.Form{source: %Ash.Changeset{} = changeset}}) do
    changeset.action_type == :update and
      Ash.Changeset.get_attribute(changeset, :late_change?) == true
  end

  defp late?(_form), do: false
end
