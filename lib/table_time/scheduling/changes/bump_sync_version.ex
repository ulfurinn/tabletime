defmodule TableTime.Scheduling.Changes.BumpSyncVersion do
  @moduledoc """
  Marks a session or a date poll for a Discord sync, by incrementing its
  version in the SQL UPDATE itself, and runs the sync's AshOban trigger right
  away.

  The trigger's own schedule would find the session within a minute; running
  it from here only saves the wait.
  """

  use Ash.Resource.Change

  require Ash.Expr

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.atomic_update(:sync_version, Ash.Expr.expr(sync_version + 1))
    |> run_trigger()
  end

  @impl true
  def atomic(changeset, _opts, _context) do
    {:atomic, run_trigger(changeset), %{sync_version: Ash.Expr.expr(sync_version + 1)}}
  end

  # Never as the actor: the sync is nobody's action, and one job per record
  # is enough whoever made the change.
  defp run_trigger(changeset) do
    Ash.Changeset.after_action(changeset, fn _changeset, record ->
      AshOban.run_trigger(record, :sync_discord)
      {:ok, record}
    end)
  end
end
