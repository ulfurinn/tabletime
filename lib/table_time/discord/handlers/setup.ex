defmodule TableTime.Discord.Handlers.Setup do
  @moduledoc "`/tabletime-setup`: the booking channel and the server's time zone."

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTime.TimeZones

  def handle(%{kind: :autocomplete, focused: {"timezone", typed}}, _context),
    do: typed |> matching() |> Enum.map(&{&1, &1}) |> Response.choices()

  def handle(%{kind: :autocomplete}, _context), do: Response.choices([])

  def handle(%{options: options}, %{guild: guild, actor: actor}) do
    settings = %{
      booking_channel_id: options["channel"],
      default_timezone: options["timezone"]
    }

    case Scheduling.setup_guild(guild, settings, actor: actor) do
      {:ok, guild} ->
        Response.message(
          "Table Time is set up: sessions are posted in <##{guild.booking_channel_id}>, " <>
            "in #{guild.default_timezone} time. Make sure I can send messages and create " <>
            "threads there."
        )

      {:error, error} ->
        Response.message(ErrorText.from(error))
    end
  end

  # Cities that start with what was typed come first.
  defp matching(typed) do
    typed = normalize(typed)

    # A fixed list of names, not database records.
    # credo:disable-for-lines:3 Llamex.Check.NoDBWorkInMemory
    TimeZones.all()
    |> Enum.filter(&String.contains?(normalize(&1), typed))
    |> Enum.sort_by(&{not String.starts_with?(city(&1), typed), &1})
  end

  defp city(zone), do: zone |> normalize() |> String.split("/") |> List.last()

  defp normalize(text), do: text |> String.downcase() |> String.replace("_", " ") |> String.trim()
end
