defmodule TableTime.Discord.TextFields do
  @moduledoc """
  Reading the plain text people type in Discord into action params, the same
  way for bookings and series: a field that isn't there is left alone, and an
  empty one is cleared.
  """

  @doc "Trimmed text, or `nil` when there's nothing in it."
  @spec blank_to_nil(String.t() | nil) :: String.t() | nil
  def blank_to_nil(nil), do: nil

  def blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  @doc "Free-text fields, as `{field, param}`; only those given."
  @spec text_params(map(), [{String.t(), atom()}]) :: map()
  def text_params(fields, mapping) do
    for {field, param} <- mapping,
        is_map_key(fields, field),
        into: %{},
        do: {param, blank_to_nil(fields[field])}
  end

  @doc "The `\"capacity\"` field: a whole number, or empty for no limit."
  @spec capacity(map()) :: {:ok, map()} | {:invalid, String.t()}
  def capacity(%{"capacity" => text}) do
    case blank_to_nil(text) do
      nil ->
        {:ok, %{capacity: nil}}

      text ->
        case Integer.parse(text) do
          {number, ""} -> {:ok, %{capacity: number}}
          _ -> {:invalid, "Capacity must be a whole number, or empty for no limit."}
        end
    end
  end

  def capacity(_fields), do: {:ok, %{}}

  @doc "The options for acting as the person, in their server."
  @spec opts(map()) :: keyword()
  def opts(%{guild: guild, actor: actor}), do: [actor: actor, tenant: guild]
end
