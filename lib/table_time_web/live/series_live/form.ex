defmodule TableTimeWeb.SeriesLive.Form do
  @moduledoc """
  Starts a series or changes one, through `AshPhoenix.Form` like the session
  form. The rule is an embedded resource, so it gets a nested form
  (`inputs_for`) of its own.

  Times are wall-clock times in the series' time zone; the end becomes the
  duration, and an end at or before the start is after midnight. On edit,
  "Starting from" picks the first night the change applies to, and the nights
  it would move or cancel late are listed before saving.
  """

  use TableTimeWeb, :live_view

  alias TableTime.Accounts.GuildMembership
  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning
  alias TableTime.Scheduling.Series
  alias TableTime.Scheduling.Series.Propagation
  alias TableTime.TimeZones

  require Ash.Query

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @weekdays Enum.with_index(
              ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday),
              &{&1, &2 + 1}
            )

  @nths [{"1st", 1}, {"2nd", 2}, {"3rd", 3}, {"4th", 4}, {"Last", -1}]

  @frequencies [
    {"Every week, or every few weeks", :weekly},
    {"Once a month", :monthly_nth_weekday}
  ]

  @impl true
  def mount(params, _session, socket) do
    %{current_user: user, current_guild: guild} = socket.assigns
    venues = Scheduling.list_venues!(actor: user, tenant: guild, query: [sort: [name: :asc]])

    socket =
      assign(socket,
        venues: venues,
        hosts: hosts(guild),
        timezones: TimeZones.all(),
        weekdays: @weekdays,
        nths: @nths,
        frequencies: @frequencies,
        late_nights: []
      )

    case socket.assigns.live_action do
      :new -> {:ok, new(socket)}
      :edit -> edit(socket, params)
    end
  end

  defp new(socket) do
    %{current_user: user, current_guild: guild} = socket.assigns
    today = Scheduling.today(guild.default_timezone)

    form =
      AshPhoenix.Form.for_create(Series, :create,
        as: "series",
        actor: user,
        tenant: guild,
        params: %{
          "starts_on" => Date.to_iso8601(today),
          "start_time" => "19:00",
          "end_time" => "23:00",
          "recurrence" => %{
            "frequency" => "weekly",
            "interval" => "1",
            "weekday" => to_string(Date.day_of_week(today))
          }
        },
        transform_params: &transform_params/2
      )

    assign(socket,
      page_title: "Start a series",
      series: nil,
      froms: [],
      form: to_form(form),
      frequency: "weekly"
    )
  end

  defp edit(socket, params) do
    %{current_user: user, current_guild: guild} = socket.assigns

    with {:ok, series} <- Scheduling.get_series(params["id"], actor: user, tenant: guild),
         true <- series.status != :ended,
         true <- Ash.can?({series, :update}, user, tenant: guild) do
      froms = upcoming_dates(series, guild)
      from = if params["from"] in froms, do: params["from"], else: List.first(froms)

      form =
        AshPhoenix.Form.for_update(series, :update,
          as: "series",
          actor: user,
          tenant: guild,
          params: edit_params(series, from),
          transform_params: &transform_params/2
        )

      {:ok,
       assign(socket,
         page_title: "Edit #{series.title}",
         series: series,
         froms: froms,
         hosts: with_current_host(socket.assigns.hosts, series.default_host_id),
         form: to_form(form),
         frequency: to_string(series.recurrence.frequency)
       )}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "You can't edit that series.")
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
      <.header>{@page_title}</.header>

      <p :if={@venues == []} id="no-venues">
        This server has no venues yet.
        <.link navigate={~p"/g/#{@current_guild.id}/venues"}>Add one</.link>
        first.
      </p>

      <.form for={@form} id="series-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:title]} label="Title" placeholder="Board game night" />
        <.input
          field={@form[:venue_id]}
          type="select"
          label="Venue"
          prompt="Choose a venue"
          options={Enum.map(@venues, &{&1.name, &1.id})}
        />

        <fieldset id="series-rule">
          <legend>When</legend>
          <.inputs_for :let={rule} field={@form[:recurrence]}>
            <.input field={rule[:frequency]} type="select" label="How often" options={@frequencies} />
            <.input
              :if={@frequency == "monthly_nth_weekday"}
              field={rule[:nth]}
              type="select"
              label="Which"
              options={@nths}
            />
            <.input field={rule[:weekday]} type="select" label="Day" options={@weekdays} />
            <.input
              :if={@frequency == "weekly"}
              field={rule[:interval]}
              type="number"
              min="1"
              max="52"
              label="Every how many weeks"
            />
          </.inputs_for>
        </fieldset>

        <.input :if={!@series} field={@form[:starts_on]} type="date" label="First night on or after" />
        <.input field={@form[:ends_on]} type="date" label="Last night (empty for no end)" />
        <.input field={@form[:start_time]} type="time" label="Starts" />
        <.input field={@form[:end_time]} type="time" label="Ends" />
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
        <.input
          field={@form[:default_host_id]}
          type="select"
          label="Host"
          prompt="Nobody: ask for a volunteer each night"
          options={@hosts}
        />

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

        <.input
          :if={@series && @froms != []}
          field={@form[:from]}
          type="select"
          label="Starting from"
          options={@froms}
        />

        <div :if={@late_nights != []} id="late-nights" class="warning">
          <p>{LateWarning.text()}</p>
          <ul>
            <li :for={night <- @late_nights}>
              {Calendar.strftime(
                TableTimeWeb.TimeFormat.to_local(night.starts_at, night.timezone),
                "%a %-d %b, %H:%M"
              )}
            </li>
          </ul>
        </div>

        <.button variant="primary" id="save-series" phx-disable-with="Saving…">
          {if @series, do: "Save changes", else: "Start it"}
        </.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"series" => params}, socket) do
    form = AshPhoenix.Form.validate(socket.assigns.form, params)

    {:noreply,
     assign(socket,
       form: form,
       frequency: frequency(params, socket),
       late_nights: late_nights(form, socket)
     )}
  end

  def handle_event("save", %{"series" => params}, socket) do
    guild = socket.assigns.current_guild

    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, series} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(socket.assigns.series, do: "Series updated.", else: "Series started.")
         )
         |> push_navigate(to: ~p"/g/#{guild.id}/series/#{series.id}")}

      {:error, form} ->
        {:noreply, assign(socket, form: form, late_nights: late_nights(form, socket))}
    end
  end

  defp frequency(%{"recurrence" => %{"frequency" => frequency}}, _socket), do: frequency
  defp frequency(_params, socket), do: socket.assigns.frequency

  # The textarea holds one game per line, and a weekly rule has no "which".
  defp transform_params(params, _type) do
    params
    |> games()
    |> weekly()
  end

  defp games(params) do
    case Map.pop(params, "planned_games_text") do
      {nil, params} ->
        params

      {text, params} ->
        games = text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
        Map.put(params, "planned_games", games)
    end
  end

  defp weekly(%{"recurrence" => %{"frequency" => "weekly"} = rule} = params),
    do: Map.put(params, "recurrence", Map.put(rule, "nth", nil))

  defp weekly(%{"frequency" => "weekly"} = rule), do: Map.put(rule, "nth", nil)
  defp weekly(params), do: params

  defp edit_params(series, from) do
    %{
      "from" => from,
      "start_time" => Calendar.strftime(series.start_time, "%H:%M"),
      "end_time" =>
        series.start_time
        |> Time.add(series.duration_minutes, :minute)
        |> Calendar.strftime("%H:%M"),
      "planned_games_text" => Enum.join(series.planned_games, "\n")
    }
  end

  defp late_nights(_form, %{assigns: %{series: nil}}), do: []

  defp late_nights(
         %Phoenix.HTML.Form{source: %AshPhoenix.Form{source: %Ash.Changeset{} = changeset}},
         socket
       ),
       do: Propagation.late_nights(changeset, socket.assigns.current_guild)

  defp late_nights(_form, _socket), do: []

  # Dates of the nights still to come, for "Starting from".
  defp upcoming_dates(series, guild) do
    series.id
    |> Scheduling.list_series_nights!(tenant: guild, authorize?: false)
    |> Enum.map(&Date.to_iso8601(&1.occurrence_date))
    |> Enum.uniq()
  end

  # A host who has left the server stays the host until someone picks another;
  # without them in the list, saving would quietly drop them.
  # Members can't see users they share no server with, so it goes unnamed.
  defp with_current_host(hosts, nil), do: hosts

  defp with_current_host(hosts, host_id) do
    if List.keymember?(hosts, host_id, 1),
      do: hosts,
      else: hosts ++ [{"Someone who has left the server", host_id}]
  end

  # Members can only read their own membership, but a series' host is
  # picked from all of them; the guild is the user's own (`GuildScope`).
  defp hosts(guild) do
    GuildMembership
    |> Ash.Query.filter(guild_id == ^guild.id)
    |> Ash.Query.load(user: [:display_name])
    |> Ash.read!(authorize?: false)
    |> Enum.map(&{&1.user.display_name, &1.user_id})
    |> Enum.sort_by(&String.downcase(elem(&1, 0)))
  end
end
