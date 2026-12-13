defmodule TableTime.Discord.Interactions do
  @moduledoc """
  Answers Discord interactions: finds the guild and the user, picks the
  handler, and sends its response. Every interaction gets exactly one answer,
  within Discord's three seconds, so handlers only touch the database.

  A handler is a module with `handle(interaction, %{guild: guild, actor: user})`
  that returns a `TableTime.Discord.Response`.
  """

  require Logger

  alias TableTime.Discord.API
  alias TableTime.Discord.Commands
  alias TableTime.Discord.Handlers
  alias TableTime.Discord.Identity
  alias TableTime.Discord.Response
  alias TableTime.Scheduling

  @not_set_up "Table Time isn't set up here yet. Someone with Manage Server can run /tabletime-setup."

  @intents %{
    setup: Handlers.Setup,
    book: Handlers.Book,
    edit: Handlers.Edit,
    cancel: Handlers.Cancel,
    list_sessions: Handlers.Sessions,
    calendar: Handlers.Calendar,
    list_series: Handlers.Series,
    new_series: Handlers.Series,
    edit_series: Handlers.Series,
    pause_series: Handlers.Series,
    resume_series: Handlers.Series,
    end_series: Handlers.Series,
    new_poll: Handlers.Poll,
    poll_session: Handlers.Poll,
    close_poll: Handlers.Poll,
    cancel_poll: Handlers.Poll
  }

  # Buttons and forms, by what their custom ID starts with.
  @components %{
    "join" => Handlers.Participation,
    "leave" => Handlers.Participation,
    "host" => Handlers.Participation,
    "vote" => Handlers.PollVote,
    "prompt" => Handlers.Prompt,
    "form" => Handlers.Form,
    "retry" => Handlers.Form,
    "confirm" => Handlers.Form,
    "discard" => Handlers.Form
  }

  @spec handle(map()) :: :ok
  def handle(interaction) do
    case API.respond(interaction.id, interaction.token, response(interaction)) do
      {:ok, _} ->
        :ok

      {:error, error} ->
        Logger.warning("Couldn't answer an interaction: #{Exception.message(error)}")
    end

    :ok
  end

  defp response(interaction) do
    handler = handler(interaction)

    case guild(interaction, handler) do
      nil -> unavailable(interaction, @not_set_up)
      _guild when handler == nil -> unavailable(interaction, "That isn't available any more.")
      guild -> run(handler, interaction, guild)
    end
  rescue
    exception ->
      Logger.error("Interaction failed: " <> Exception.format(:error, exception, __STACKTRACE__))

      unavailable(interaction, "Something went wrong. Try again.")
  end

  defp run(handler, interaction, guild) do
    actor = Identity.actor(guild, interaction.member)
    handler.handle(interaction, %{guild: guild, actor: actor})
  end

  # The guild, if it can be used; for setup it doesn't have to be set up yet.
  defp guild(interaction, handler) do
    case Scheduling.get_guild_by_discord_id(interaction.guild_id, authorize?: false) do
      {:ok, %{active?: true} = guild}
      when guild.booking_channel_id != nil or handler == Handlers.Setup ->
        guild

      _ ->
        nil
    end
  end

  # Autocomplete can't show a message.
  defp unavailable(%{kind: :autocomplete}, _text), do: Response.choices([])
  defp unavailable(_interaction, text), do: Response.message(text)

  defp handler(%{kind: kind, path: path}) when kind in [:command, :autocomplete] do
    case Commands.resolve(path) do
      {:ok, intent} -> @intents[intent]
      :error -> nil
    end
  end

  defp handler(%{custom_id: custom_id}) do
    [prefix | _] = String.split(custom_id, ":", parts: 2)
    @components[prefix]
  end
end
