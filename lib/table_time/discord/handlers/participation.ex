defmodule TableTime.Discord.Handlers.Participation do
  @moduledoc "The Join, Leave and Host this buttons on session messages."

  require Ash.Query

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Response
  alias TableTime.Scheduling
  alias TableTime.Scheduling.Participant

  def handle(%{custom_id: "join:" <> session_id}, %{guild: guild, actor: actor}) do
    case Scheduling.join_session(session_id, actor: actor, tenant: guild) do
      {:ok, _} -> Response.message("You're going.")
      {:error, error} -> Response.message(ErrorText.from(error))
    end
  end

  def handle(%{custom_id: "host:" <> session_id}, %{guild: guild, actor: actor}) do
    with {:ok, session} <- Scheduling.get_session(session_id, actor: actor, tenant: guild),
         {:ok, _} <- Scheduling.claim_host(session, actor: actor, tenant: guild) do
      Response.message("You're hosting.")
    else
      {:error, %Ash.Error.Invalid{}} -> Response.message("Someone is hosting it already.")
      {:error, error} -> Response.message(ErrorText.from(error))
    end
  end

  def handle(%{custom_id: "leave:" <> session_id}, %{guild: guild, actor: actor}) do
    user_id = actor.id

    participant =
      Participant
      |> Ash.Query.filter(session_id == ^session_id and user_id == ^user_id)
      |> Ash.read_one!(actor: actor, tenant: guild)

    with %Participant{} <- participant,
         :ok <- Scheduling.leave_session(participant, actor: actor, tenant: guild) do
      Response.message("You're no longer going.")
    else
      nil -> Response.message("You weren't going.")
      {:error, error} -> Response.message(ErrorText.from(error))
    end
  end
end
