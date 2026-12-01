defmodule TableTime.Discord.Response do
  @moduledoc "Answers to interactions, as Discord's API takes them."

  @message 4
  @update 7
  @choices 8
  @modal 9
  @ephemeral 64
  @input_max 100
  @message_max 2000

  @doc "How much a message holds."
  def message_max, do: @message_max

  @doc "A message only the person who acted sees. Options: `:buttons`, as `{label, custom_id}`."
  def message(content, opts \\ []), do: %{type: @message, data: data(content, opts)}

  @doc "Replaces the message the pressed button is on."
  def update(content), do: %{type: @update, data: data(content, [])}

  @doc "Autocomplete choices, as `{name, value}`; Discord takes 25, of 100 characters."
  def choices(choices) do
    choices =
      for {name, value} <- Enum.take(choices, 25) do
        %{name: TableTime.Discord.Payloads.truncate(name, 100), value: value}
      end

    %{type: @choices, data: %{choices: choices}}
  end

  @doc "How much a form's input holds unless it says otherwise."
  def default_max, do: @input_max

  @doc """
  A form. Inputs are maps with `:id`, `:label` and optionally `:value`,
  `:placeholder`, `:required?`, `:long?` and `:max`; at most five.

  They're in action rows, which Discord has deprecated here: Nostrum can't
  read the newer labels.
  """
  def modal(custom_id, title, inputs) do
    %{
      type: @modal,
      data: %{custom_id: custom_id, title: title, components: Enum.map(inputs, &input_row/1)}
    }
  end

  defp data(content, opts) do
    %{
      content: TableTime.Discord.Payloads.truncate(content, @message_max),
      flags: @ephemeral,
      allowed_mentions: %{parse: []},
      components: button_rows(opts[:buttons] || [])
    }
  end

  defp button_rows([]), do: []

  defp button_rows(buttons) do
    components =
      for {label, custom_id} <- buttons,
          do: %{type: 2, style: 2, label: label, custom_id: custom_id}

    [%{type: 1, components: components}]
  end

  defp input_row(input) do
    component =
      %{
        type: 4,
        custom_id: input.id,
        label: input.label,
        style: if(input[:long?], do: 2, else: 1),
        required: Map.get(input, :required?, true),
        max_length: input[:max] || @input_max
      }
      |> put_present(:value, input[:value])
      |> put_present(:placeholder, input[:placeholder])

    %{type: 1, components: [component]}
  end

  defp put_present(map, _key, value) when value in [nil, ""], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
