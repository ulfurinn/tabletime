defmodule TableTime.Scheduling.Recurrence do
  @moduledoc """
  When a series' nights fall: weekly (every `interval` weeks on `weekday`),
  or monthly on the `nth` `weekday` of the month (`-1` for the last one).

  Weekdays are ISO: 1 is Monday, 7 is Sunday.

  It's an *embedded resource*: an Ash resource with no table of its own,
  stored as a map in a column of the resource that holds it (here
  `Series.recurrence`). It still gets attributes, constraints, validations
  and actions, so a form can edit it like any other resource.
  """

  use Ash.Resource, data_layer: :embedded

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  validations do
    validate present(:nth),
      where: attribute_equals(:frequency, :monthly_nth_weekday),
      message: "pick which week of the month"

    validate absent(:nth),
      where: attribute_equals(:frequency, :weekly),
      message: "is only for monthly series"

    # 0 isn't a week of the month.
    validate one_of(:nth, [1, 2, 3, 4, -1]), where: present(:nth)
  end

  attributes do
    attribute :frequency, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:weekly, :monthly_nth_weekday]
    end

    attribute :interval, :integer do
      description "Weeks between nights; weekly only."
      allow_nil? false
      default 1
      public? true
      constraints min: 1, max: 52
    end

    attribute :weekday, :integer do
      allow_nil? false
      public? true
      constraints min: 1, max: 7
    end

    attribute :nth, :integer do
      description "Which week of the month, 1 to 4, or -1 for the last; monthly only."
      public? true
      constraints min: -1, max: 4
    end
  end

  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  @doc ~S'For people: "Every Tuesday", "Every 2 weeks on Sunday", "Last Friday of the month".'
  @spec describe(t()) :: String.t()
  def describe(%{frequency: :weekly, interval: 1, weekday: weekday}),
    do: "Every #{weekday_name(weekday)}"

  def describe(%{frequency: :weekly, interval: interval, weekday: weekday}),
    do: "Every #{interval} weeks on #{weekday_name(weekday)}"

  def describe(%{frequency: :monthly_nth_weekday, nth: nth, weekday: weekday}),
    do: "#{ordinal(nth)} #{weekday_name(weekday)} of the month"

  defp weekday_name(weekday), do: Enum.at(@weekdays, weekday - 1)

  defp ordinal(-1), do: "Last"
  defp ordinal(1), do: "1st"
  defp ordinal(2), do: "2nd"
  defp ordinal(3), do: "3rd"
  defp ordinal(n), do: "#{n}th"

  @doc """
  The nights of `rule` from `from` to `until`, both included and in order,
  for a series that starts on `starts_on`. Weekly nights count from the first
  `weekday` on or after `starts_on`, so "every 2 weeks" keeps its rhythm.
  """
  @spec dates(t(), Date.t(), Date.t(), Date.t()) :: [Date.t()]
  def dates(rule, starts_on, from, until) do
    from = Enum.max([starts_on, from], Date)

    if Date.after?(from, until),
      do: [],
      else: do_dates(rule, starts_on, from, until)
  end

  defp do_dates(%{frequency: :weekly} = rule, starts_on, from, until) do
    first = Date.add(starts_on, Integer.mod(rule.weekday - Date.day_of_week(starts_on), 7))
    step = rule.interval * 7
    behind = Date.diff(from, first)
    skip = if behind > 0, do: div(behind + step - 1, step), else: 0

    first
    |> Date.add(skip * step)
    |> Stream.iterate(&Date.add(&1, step))
    |> Enum.take_while(&(not Date.after?(&1, until)))
  end

  defp do_dates(%{frequency: :monthly_nth_weekday} = rule, _starts_on, from, until) do
    Date.beginning_of_month(from)
    |> Stream.iterate(&(&1 |> Date.end_of_month() |> Date.add(1)))
    |> Stream.take_while(&(not Date.after?(&1, until)))
    |> Stream.map(&nth_weekday(&1, rule.weekday, rule.nth))
    |> Enum.filter(&(not Date.before?(&1, from) and not Date.after?(&1, until)))
  end

  defp nth_weekday(month_start, weekday, -1) do
    month_end = Date.end_of_month(month_start)
    Date.add(month_end, -Integer.mod(Date.day_of_week(month_end) - weekday, 7))
  end

  defp nth_weekday(month_start, weekday, nth) do
    first = Date.add(month_start, Integer.mod(weekday - Date.day_of_week(month_start), 7))
    Date.add(first, (nth - 1) * 7)
  end
end
