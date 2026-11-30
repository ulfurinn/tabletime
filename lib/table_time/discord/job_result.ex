defmodule TableTime.Discord.JobResult do
  @moduledoc "Turns what a Discord job came to into an Ash generic action's result."

  alias AshOban.Errors.SnoozeJob

  def to_action(:ok), do: :ok
  def to_action({:snooze, seconds}), do: {:error, SnoozeJob.exception(snooze_for: seconds)}
  def to_action({:error, error}), do: {:error, error}
end
