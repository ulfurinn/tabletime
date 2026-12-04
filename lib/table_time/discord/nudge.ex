defmodule TableTime.Discord.Nudge do
  @moduledoc """
  Keeps a series alive: a few days before a night nobody hosts yet, asks
  the booking channel for a volunteer, once. The message says whether anyone
  has joined, and has the Join and Host this buttons. It mentions nobody.

  It's posted as a reply to the night's message when there is one. A
  refusal from Discord is logged and not retried.
  """

  require Logger

  alias TableTime.Discord.API
  alias TableTime.Discord.Error
  alias TableTime.Discord.Payloads
  alias TableTime.Scheduling

  @spec run(String.t(), String.t()) :: :ok | {:snooze, pos_integer()} | {:error, Error.t()}
  def run(session_id, guild_id) do
    guild = Scheduling.get_guild!(guild_id, authorize?: false)

    with true <- guild.active? and guild.booking_channel_id != nil,
         {:ok, session} <-
           Scheduling.get_session(session_id,
             tenant: guild,
             authorize?: false,
             load: [:series | Payloads.loads()]
           ),
         # Jobs don't check the trigger's condition again, and it may have
         # changed since the job was queued.
         true <- wanted?(session) do
      post(session, guild)
    else
      _ -> :ok
    end
  end

  defp wanted?(session) do
    session.status == :scheduled and session.host_id == nil and session.nudged_at == nil and
      session.series != nil and session.series.status == :active and
      DateTime.after?(session.starts_at, DateTime.utc_now())
  end

  defp post(session, guild) do
    case API.create_message(guild.booking_channel_id, Payloads.nudge_message(session, guild)) do
      {:ok, _} ->
        mark_nudged(session, guild)

      {:error, %Error{retry_after: seconds}} when is_integer(seconds) ->
        {:snooze, seconds}

      {:error, %Error{kind: :retry} = error} ->
        {:error, error}

      {:error, error} ->
        Logger.warning(
          "Discord refused the nudge for session #{session.id} of guild #{guild.id}: " <>
            Exception.message(error)
        )

        mark_nudged(session, guild)
    end
  end

  defp mark_nudged(session, guild) do
    session
    |> Ash.Changeset.for_update(:mark_nudged, %{}, tenant: guild, authorize?: false)
    |> Ash.update!()

    :ok
  end
end
