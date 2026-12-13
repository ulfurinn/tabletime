defmodule TableTime.Discord.EventMerge do
  @moduledoc """
  Decides, field by field, what to take from a session's Discord event and
  what to send to it.

  Each side is compared with the baseline, what the event had when the two
  last agreed. A field only Discord changed is pulled; anything else that
  differs is pushed, so Table Time wins when both changed it. The start and
  the end count as one field, so a session is never half moved. Without a
  baseline, nothing is pulled.
  """

  @fields [:name, :description, :location, :times]

  @spec merge(map() | nil, map(), map()) :: %{pull: map(), push: map()}
  def merge(baseline, discord, desired) do
    Enum.reduce(@fields, %{pull: %{}, push: %{}}, fn field, acc ->
      ours = value(desired, field)
      theirs = value(discord, field)

      cond do
        ours == theirs -> acc
        baseline != nil and ours == value(baseline, field) -> put(acc, :pull, field, theirs)
        true -> put(acc, :push, field, ours)
      end
    end)
  end

  defp value(fields, :times), do: {fields.starts_at, fields.ends_at}
  defp value(fields, field), do: Map.fetch!(fields, field)

  defp put(acc, side, :times, {starts_at, ends_at}),
    do: Map.update!(acc, side, &Map.merge(&1, %{starts_at: starts_at, ends_at: ends_at}))

  defp put(acc, side, field, value), do: Map.update!(acc, side, &Map.put(&1, field, value))
end
