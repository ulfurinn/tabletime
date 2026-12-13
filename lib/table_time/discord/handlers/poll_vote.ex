defmodule TableTime.Discord.Handlers.PollVote do
  @moduledoc "The day buttons on poll messages: each press votes for the day, or takes the vote back."

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTime.Scheduling.DatePollOption
  alias TableTimeWeb.PollFormat

  def handle(%{custom_id: "vote:" <> option_id}, %{guild: guild, actor: actor}) do
    opts = [actor: actor, tenant: guild]

    with {:ok, option} <- Ash.get(DatePollOption, option_id, opts),
         {:ok, result} <- Scheduling.toggle_day_vote(option.id, opts) do
      Response.message(said(result, PollFormat.day(option.date)))
    else
      {:error, error} -> Response.message(ErrorText.from(error))
    end
  end

  defp said(:voted, day), do: "You voted for #{day}."
  defp said(:unvoted, day), do: "You took back your vote for #{day}."
end
