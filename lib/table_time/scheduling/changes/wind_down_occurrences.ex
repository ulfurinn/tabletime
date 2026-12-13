defmodule TableTime.Scheduling.Changes.WindDownOccurrences do
  @moduledoc """
  When a series is paused or ended, its upcoming nights go too, even ones
  changed on their own: empty ones are removed, and the others are cancelled
  so that people going, or voting on the day, are told. With `end?: true`, the series also ends
  today, as it is in the series' time zone.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias TableTime.Scheduling.Series.Propagation
  alias TableTime.Scheduling.Session

  @impl true
  def change(changeset, opts, context) do
    changeset
    |> end_today(opts[:end?])
    |> Ash.Changeset.after_action(fn changeset, series ->
      with :ok <- wind_down(series, changeset.tenant, context.actor), do: {:ok, series}
    end)
  end

  defp end_today(changeset, true) do
    today = TableTime.Scheduling.today(changeset.data.timezone)
    ends_on = changeset.data.ends_on

    if ends_on == nil or Date.after?(ends_on, today),
      do:
        Ash.Changeset.force_change_attribute(
          changeset,
          :ends_on,
          Enum.max([today, changeset.data.starts_on], Date)
        ),
      else: changeset
  end

  defp end_today(changeset, _), do: changeset

  defp wind_down(series, guild, actor) do
    now = DateTime.utc_now()

    Session
    |> Ash.Query.filter(series_id == ^series.id and status == :scheduled and starts_at > ^now)
    |> Ash.Query.load([:participants, :interests, :date_polls])
    |> Ash.read!(tenant: guild, authorize?: false)
    |> Enum.reduce_while(:ok, fn session, :ok ->
      case Propagation.drop(session, series.default_host_id, guild, actor) do
        {:error, error} -> {:halt, {:error, error}}
        _ -> {:cont, :ok}
      end
    end)
  end
end
