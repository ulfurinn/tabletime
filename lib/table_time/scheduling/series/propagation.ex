defmodule TableTime.Scheduling.Series.Propagation do
  @moduledoc """
  Carries a series edit over to its nights from a given date on ("this and
  following"), matching nights to the new rule strictly by date:

    * a night whose date is still in the rule is updated in place, and keeps
      who's going;
    * a night whose date isn't is removed if it's empty, and cancelled
      otherwise, with the usual late-change warnings;
    * a date of the rule with no night yet gets one.

  Nights changed on their own (`detached?`), cancelled or already started are
  never touched, and their dates are never booked again. Nights dated before
  the series' `starts_on` were booked under an earlier rule (one changed from
  a later date on): they keep their date and only take the other changes.
  """

  require Ash.Query

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Changes.SetTimesFromLocal
  alias TableTime.Scheduling.{Recurrence, Series, Session}
  alias TableTime.Scheduling.Series.Materialise

  @type plan :: %{keep: [Session.t()], drop: [Session.t()], add: [Date.t()]}

  @doc """
  What to do with `occurrences` (a series' nights from some date on) for a
  rule whose dates are now `rule_dates`. Nights before `starts_on` are kept
  whatever their date.
  """
  @spec plan([Date.t()], [Session.t()], DateTime.t(), Date.t() | nil) :: plan()
  def plan(rule_dates, occurrences, now, starts_on \\ nil) do
    taken = MapSet.new(occurrences, & &1.occurrence_date)
    wanted = MapSet.new(rule_dates)

    {keep, drop} =
      occurrences
      |> Enum.filter(&open?(&1, now))
      |> Enum.split_with(
        &(MapSet.member?(wanted, &1.occurrence_date) or
            (starts_on != nil and Date.before?(&1.occurrence_date, starts_on)))
      )

    %{keep: keep, drop: drop, add: Enum.reject(rule_dates, &MapSet.member?(taken, &1))}
  end

  defp open?(session, now) do
    session.status == :scheduled and not session.detached? and
      DateTime.compare(session.starts_at, now) == :gt
  end

  @doc """
  Whether a night can be removed without anyone noticing: nobody is going or
  interested or took on hosting it (the series' `default_host_id` doesn't
  count), and neither it nor a poll on its day was ever posted on Discord,
  where removing it would leave its event or message behind. A night whose
  day is being voted on isn't empty either: cancelling it closes the poll,
  which tells the voters. Needs `participants`, `interests` and `date_polls`
  loaded.
  """
  @spec empty?(Session.t(), String.t() | nil) :: boolean()
  def empty?(session, default_host_id \\ nil) do
    # A host counts as someone going, unless it's only the series' own.
    session.host_id in [nil, default_host_id] and
      session.participants == [] and session.interests == [] and
      is_nil(session.discord_event_id) and is_nil(session.discord_message_id) and
      not Enum.any?(session.date_polls, &(&1.status == :open or &1.discord_message_id != nil))
  end

  @doc """
  The first date a `Series.update` changeset applies to: its `from`, but
  never before today in the series' time zone.
  """
  @spec from(Ash.Changeset.t()) :: Date.t()
  def from(changeset) do
    today = TableTime.Scheduling.today(Ash.Changeset.get_attribute(changeset, :timezone))

    case Ash.Changeset.get_argument(changeset, :from) do
      nil -> today
      from -> Enum.max([from, today], Date)
    end
  end

  @doc "Whether the edit changes when nights fall."
  @spec rule_changed?(Ash.Changeset.t()) :: boolean()
  def rule_changed?(changeset) do
    old = changeset.data.recurrence
    new = Ash.Changeset.get_attribute(changeset, :recurrence)
    fields = [:frequency, :interval, :weekday, :nth]
    Map.take(old, fields) != Map.take(new, fields)
  end

  @doc """
  Applies the edit from `series_before` to `series_after` to the nights from
  `from` on, as `actor`.
  """
  @spec run(Series.t(), Series.t(), Date.t(), Ash.ToTenant.t(), term()) ::
          {:ok, Series.t()} | {:error, term()}
  def run(series_before, series_after, from, guild, actor) do
    %{keep: keep, drop: drop} = changes(series_before, series_after, from, guild)

    with :ok <- each(keep, &update(&1, guild, actor)),
         :ok <- each(drop, &drop(&1, series_before.default_host_id, guild, actor)) do
      Materialise.run(series_after, guild)
    end
  end

  @doc """
  The nights a pending `Series.update` changeset would move or cancel inside
  the guild's late-change window, where calendar subscribers may not see it
  in time.
  """
  @spec late_nights(Ash.Changeset.t(), map()) :: [Session.t()]
  def late_nights(%Ash.Changeset{valid?: false}, _guild), do: []

  def late_nights(changeset, guild) do
    case Ash.Changeset.apply_attributes(changeset) do
      {:ok, series_after} ->
        %{keep: keep, drop: drop} =
          changes(changeset.data, series_after, from(changeset), guild)

        moved =
          for {session, params} <- keep,
              {starts, ends} = utc(params),
              moves?(session, starts, ends, params.venue_id),
              Scheduling.within_late_window?(
                Enum.min([session.starts_at, starts], DateTime),
                guild
              ),
              do: session

        cancelled =
          for session <- drop,
              not empty?(session, changeset.data.default_host_id),
              Scheduling.within_late_window?(session.starts_at, guild),
              do: session

        Enum.sort_by(moved ++ cancelled, & &1.starts_at, DateTime)

      {:error, _} ->
        []
    end
  end

  defp moves?(session, starts, ends, venue_id) do
    starts != session.starts_at or ends != session.ends_at or venue_id != session.venue_id
  end

  defp utc(params) do
    {:ok, starts} = SetTimesFromLocal.to_utc(params.starts_at_local, params.timezone)

    {:ok, ends} = SetTimesFromLocal.to_utc(params.ends_at_local, params.timezone)

    {starts, ends}
  end

  # The plan, with what each kept night is to become.
  defp changes(series_before, series_after, from, guild) do
    today = TableTime.Scheduling.today(series_after.timezone)
    through = Date.add(today, Materialise.horizon_days())

    until =
      if series_after.ends_on, do: Enum.min([series_after.ends_on, through], Date), else: through

    rule_dates =
      Recurrence.dates(series_after.recurrence, series_after.starts_on, from, until)

    occurrences =
      Session
      |> Ash.Query.filter(series_id == ^series_before.id and occurrence_date >= ^from)
      |> Ash.Query.load([:participants, :interests, :date_polls])
      |> Ash.read!(tenant: guild, authorize?: false)

    plan = plan(rule_dates, occurrences, DateTime.utc_now(), series_after.starts_on)
    keep = for session <- plan.keep, do: {session, params(series_before, series_after, session)}
    %{plan | keep: keep}
  end

  defp params(series_before, series_after, session) do
    {starts, ends} = Materialise.occurrence_times(series_after, session.occurrence_date)

    params = %{
      title: series_after.title,
      description: series_after.description,
      capacity: series_after.capacity,
      planned_games: series_after.planned_games,
      timezone: series_after.timezone,
      venue_id: series_after.venue_id,
      starts_at_local: starts,
      ends_at_local: ends
    }

    # Someone who took the night on keeps it.
    if session.host_id in [nil, series_before.default_host_id],
      do: Map.put(params, :host_id, series_after.default_host_id),
      else: params
  end

  defp each(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        {:ok, _} -> {:cont, :ok}
        :ok -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp update({session, params}, guild, actor) do
    session
    |> Ash.Changeset.for_update(:update_from_series, params,
      actor: actor,
      tenant: guild,
      authorize?: false
    )
    |> Ash.update()
  end

  @doc false
  def drop(session, default_host_id, guild, actor) do
    if empty?(session, default_host_id),
      do: Ash.destroy(session, action: :remove_occurrence, tenant: guild, authorize?: false),
      else: Scheduling.cancel_session(session, actor: actor, tenant: guild, authorize?: false)
  end
end
