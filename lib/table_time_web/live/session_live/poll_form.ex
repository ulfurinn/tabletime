defmodule TableTimeWeb.SessionLive.PollForm do
  @moduledoc """
  Lets people vote on a session's day, through `AshPhoenix.Form`:

    * `:new` books a session with the day still open, on
      `Session :create_undecided`;
    * `:open` opens a poll on a session that has a day, on `DatePoll :open`.

  The candidate days are the `dates` argument, a list: one date input each,
  added and removed on the server by changing the form's params, so no
  JavaScript is needed. The deadline is entered as wall-clock time in the
  session's time zone (for `:new`, the one chosen or the server's) and is
  optional: the domain works out a default.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Changes.SetTimesFromLocal
  alias TableTime.Scheduling.DatePoll
  alias TableTime.Scheduling.Session
  alias TableTime.TimeZones

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @max_days 10
  @blank_days ["", ""]

  # The fields the form shows; errors on any other go above the button.
  @fields %{
    new: ~w(title venue_id dates start_time end_time closes_at capacity description timezone)a,
    open: ~w(dates closes_at)a
  }

  @impl true
  def mount(params, _session, socket) do
    %{current_user: user, current_guild: guild} = socket.assigns

    case socket.assigns.live_action do
      :new ->
        venues = Scheduling.list_venues!(actor: user, tenant: guild, query: [sort: [name: :asc]])

        form =
          AshPhoenix.Form.for_create(Session, :create_undecided,
            as: "poll",
            actor: user,
            tenant: guild,
            params: %{"dates" => @blank_days},
            transform_params: fn params, _type -> transform_params(params, nil, guild) end
          )

        {:ok,
         socket
         |> assign(
           page_title: "Let people vote on the day",
           session: nil,
           venues: venues,
           timezones: TimeZones.all()
         )
         |> assign_form(form)}

      :open ->
        with {:ok, session} <- Scheduling.get_session(params["id"], actor: user, tenant: guild),
             true <- session.status == :scheduled,
             true <- Ash.can?({session, :update}, user, tenant: guild) do
          form =
            AshPhoenix.Form.for_create(DatePoll, :open,
              as: "poll",
              actor: user,
              tenant: guild,
              params: %{"dates" => @blank_days},
              transform_params: fn params, _type -> transform_params(params, session, guild) end
            )

          {:ok,
           socket
           |> assign(page_title: "Vote on the day of #{session.title}", session: session)
           |> assign_form(form)}
        else
          _ ->
            {:ok,
             socket
             |> put_flash(:error, "You can't open a poll on that session.")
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
      <.header>
        {@page_title}
        <:subtitle>
          Members vote for the days they can make. The day is decided when voting closes, or
          earlier by the organiser.
        </:subtitle>
      </.header>

      <p :if={@live_action == :new and @venues == []} id="no-venues">
        This server has no venues yet.
        <.link navigate={~p"/g/#{@current_guild.id}/venues"}>Add one</.link>
        first.
      </p>

      <.form for={@form} id="poll-form" phx-change="validate" phx-submit="save">
        <%= if @live_action == :new do %>
          <.input field={@form[:title]} label="Title" placeholder="Game night" />
          <.input
            field={@form[:venue_id]}
            type="select"
            label="Venue"
            prompt="Choose a venue"
            options={Enum.map(@venues, &{&1.name, &1.id})}
          />
        <% end %>

        <fieldset id="poll-days" class="poll-days flow">
          <legend>Days to vote on</legend>
          <div :for={{date, index} <- Enum.with_index(@dates)} class="poll-day-input">
            <.input
              type="date"
              id={"poll_dates_#{index}"}
              name={@form[:dates].name <> "[]"}
              value={date}
              label={"Day #{index + 1}"}
            />
            <.button
              :if={length(@dates) > 2}
              type="button"
              phx-click="remove_day"
              phx-value-index={index}
              id={"remove-day-#{index}"}
              aria-label={"Remove day #{index + 1}"}
            >
              Remove
            </.button>
          </div>
          <div :if={@date_errors != []} id="poll-days-errors">
            <p :for={message <- @date_errors} class="field-error">{message}</p>
          </div>
          <.button
            :if={length(@dates) < @max_days}
            type="button"
            phx-click="add_day"
            id="add-day"
          >
            Add a day
          </.button>
        </fieldset>

        <%= if @live_action == :new do %>
          <.input field={@form[:start_time]} type="time" label="Starts at" />
          <.input field={@form[:end_time]} type="time" label="Ends at" />
        <% end %>

        <%!-- Typed as wall-clock time and sent as `closes_at` in UTC, so the
             action's errors on `closes_at` are shown here. --%>
        <div id="closes-at-field">
          <.input
            type="datetime-local"
            id={@form[:closes_at_local].id}
            name={@form[:closes_at_local].name}
            value={@closes_at_local}
            errors={@closes_errors}
            label="Voting closes (empty for the default)"
          />
        </div>

        <%= if @live_action == :new do %>
          <.input
            field={@form[:capacity]}
            type="number"
            min="1"
            max="10000"
            label="Capacity (empty for no limit)"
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
        <% end %>

        <p :for={message <- @other_errors} class="field-error">{message}</p>

        <.button variant="primary" id="save-poll" phx-disable-with="Saving…">
          {if @live_action == :new, do: "Book it", else: "Open the poll"}
        </.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"poll" => params}, socket) do
    {:noreply, assign_form(socket, AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("add_day", _params, socket) do
    update_dates(socket, fn dates ->
      if length(dates) < @max_days, do: dates ++ [""], else: dates
    end)
  end

  def handle_event("remove_day", %{"index" => index}, socket) do
    case Integer.parse(index) do
      {index, ""} -> update_dates(socket, &List.delete_at(&1, index))
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save", %{"poll" => params}, socket) do
    guild = socket.assigns.current_guild

    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, record} ->
        {session_id, message} =
          case record do
            %Session{id: id} -> {id, "Session booked. Voting on its day is open."}
            %DatePoll{session_id: id} -> {id, "Poll opened."}
          end

        {:noreply,
         socket
         |> put_flash(:info, message)
         |> push_navigate(to: ~p"/g/#{guild.id}/sessions/#{session_id}")}

      {:error, form} ->
        {:noreply, assign_form(socket, form)}
    end
  end

  # Adding or removing a day changes the params as they were typed, which are
  # then validated like any other change.
  defp update_dates(socket, fun) do
    form =
      AshPhoenix.Form.update_params(socket.assigns.form, fn params ->
        Map.put(params, "dates", fun.(dates(params)))
      end)

    {:noreply, assign_form(socket, form)}
  end

  defp assign_form(socket, %Phoenix.HTML.Form{source: form}), do: assign_form(socket, form)

  defp assign_form(socket, %AshPhoenix.Form{} = form) do
    html_form = to_form(form)
    shown = @fields[socket.assigns.live_action]

    errors = AshPhoenix.Form.errors(form)
    dates = dates(form.raw_params)
    # Days are checked once they're filled in, the rest on the first submit.
    dates_used? = form.submitted_once? or Enum.any?(dates, &(&1 != ""))

    closes_used? =
      form.submitted_once? or form.raw_params["closes_at_local"] not in [nil, ""]

    assign(socket,
      form: html_form,
      dates: dates,
      closes_at_local: form.raw_params["closes_at_local"],
      max_days: @max_days,
      date_errors: if(dates_used?, do: for({:dates, message} <- errors, do: message), else: []),
      closes_errors:
        if(closes_used?, do: for({:closes_at, message} <- errors, do: message), else: []),
      other_errors:
        if(form.submitted_once?,
          do: for({field, message} <- errors, field not in shown, do: message),
          else: []
        )
    )
  end

  defp dates(%{"dates" => dates}) when is_list(dates), do: dates
  defp dates(_params), do: @blank_days

  # The deadline is wall-clock time in the session's zone; the action takes it
  # in UTC. (Blank days, inputs not filled in yet, AshPhoenix itself leaves
  # out of an array argument.)
  defp transform_params(params, session, guild) do
    params
    |> local_deadline(zone(params, session, guild))
    |> then(fn params ->
      if session, do: Map.put(params, "session_id", session.id), else: params
    end)
  end

  # AshPhoenix keeps the transformed params and may transform them again, so
  # this leaves a deadline already in UTC alone.
  defp local_deadline(params, zone) do
    case Map.pop(params, "closes_at_local") do
      {nil, params} -> params
      {text, params} -> Map.put(params, "closes_at", closes_at(text, zone))
    end
  end

  defp zone(_params, %Session{timezone: tz}, _guild), do: tz

  defp zone(params, nil, guild) do
    case params["timezone"] do
      tz when tz in [nil, ""] -> guild.default_timezone
      tz -> tz
    end
  end

  defp closes_at(text, _zone) when text in [nil, ""], do: nil

  defp closes_at(text, zone) do
    with {:ok, naive} <- Ash.Type.cast_input(:naive_datetime, text, []),
         {:ok, utc} <- SetTimesFromLocal.to_utc(naive, zone) do
      utc
    else
      # Left as typed, for the action to refuse.
      _ -> text
    end
  end
end
