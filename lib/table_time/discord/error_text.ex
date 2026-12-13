defmodule TableTime.Discord.ErrorText do
  @moduledoc "What to tell someone on Discord when an action refuses."

  @spec from(Ash.Error.class_module() | Exception.t()) :: String.t()
  def from(%Ash.Error.Forbidden{}), do: "You're not allowed to do that."

  def from(%Ash.Error.Invalid{errors: errors}),
    do: errors |> Enum.map(&sentence/1) |> Enum.uniq() |> Enum.join(" ")

  def from(_error), do: "Something went wrong. Try again."

  defp sentence(%Ash.Error.Query.NotFound{}), do: "Not found."

  defp sentence(%{field: field, message: message} = error) when is_binary(message) do
    message =
      for {key, value} <- Map.get(error, :vars) || [], reduce: message do
        message -> String.replace(message, "%{#{key}}", to_string(value))
      end

    capitalize("#{prefix(field)}#{message}.")
  end

  defp sentence(%Ash.Error.Changes.Required{field: field}),
    do: capitalize("#{name(field)} is required.")

  defp sentence(_error), do: "That didn't work."

  # Messages about the session itself, and a poll's refusals of a vote, are
  # whole sentences already.
  defp prefix(field) when field in [nil, :session_id, :status, :default_timezone, :option_id],
    do: ""

  defp prefix(field), do: "#{name(field)} "

  defp name(field) when field in [:starts_at, :starts_at_local], do: "start"
  defp name(field) when field in [:ends_at, :ends_at_local], do: "end"

  defp name(field),
    do:
      field
      |> to_string()
      |> String.replace(~r/_id$/, "")
      |> String.replace("_", " ")

  defp capitalize(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
end
