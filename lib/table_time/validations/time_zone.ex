defmodule TableTime.Validations.TimeZone do
  @moduledoc """
  Validates that an attribute, when it's being changed, holds an IANA time
  zone name the time zone database knows.

      validate {TableTime.Validations.TimeZone, attribute: :timezone}
  """

  use Ash.Resource.Validation

  alias TableTime.TimeZones

  @impl true
  def init(opts) do
    if is_atom(opts[:attribute]) and opts[:attribute] != nil do
      {:ok, opts}
    else
      {:error, "attribute is required"}
    end
  end

  @impl true
  def validate(changeset, opts, _context) do
    attribute = opts[:attribute]

    case Ash.Changeset.fetch_change(changeset, attribute) do
      {:ok, nil} ->
        :ok

      {:ok, value} ->
        if TimeZones.valid?(value) do
          :ok
        else
          {:error, field: attribute, message: "is not a known time zone"}
        end

      :error ->
        :ok
    end
  end

  # The value is a literal from the input, so it can be checked before the
  # query runs, and the action stays atomic.
  @impl true
  def atomic(changeset, opts, context), do: validate(changeset, opts, context)
end
