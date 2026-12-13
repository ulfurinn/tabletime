defmodule TableTime.Discord.Handlers.Prompt do
  @moduledoc """
  The buttons on the question about an event made by hand. The event's
  creator answers, or a moderator; the prompt's own sync then changes the
  message.
  """

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Response
  alias TableTime.Scheduling.EventPrompt

  @answered "That's been answered already."

  def handle(%{custom_id: "prompt:dismiss:" <> id}, %{guild: guild, actor: actor}) do
    case answer(id, :dismiss, guild, actor) do
      {:ok, _} -> Response.message("OK, I'll leave it alone.")
      {:error, error} -> Response.message(error_text(error))
    end
  end

  def handle(%{custom_id: "prompt:manage:" <> id}, %{guild: guild, actor: actor}) do
    case answer(id, :request_adoption, guild, actor) do
      {:ok, _} -> Response.message("Setting it up…")
      {:error, error} -> Response.message(error_text(error))
    end
  end

  def handle(%{custom_id: "prompt:dismiss_list:" <> id}, %{guild: guild, actor: actor}) do
    opts = [actor: actor, tenant: guild]

    with {:ok, list} <- Ash.get(TableTime.Scheduling.PromptList, id, opts),
         {:ok, _} <- list |> Ash.Changeset.for_update(:dismiss_all, %{}, opts) |> Ash.update() do
      Response.message("OK, I'll leave them alone.")
    else
      {:error, error} -> Response.message(error_text(error))
    end
  end

  defp answer(id, action, guild, actor) do
    opts = [actor: actor, tenant: guild]

    with {:ok, prompt} <- Ash.get(EventPrompt, id, opts) do
      prompt
      |> Ash.Changeset.for_update(action, %{}, opts)
      |> Ash.update()
    end
  end

  defp error_text(%Ash.Error.Invalid{}), do: @answered
  defp error_text(error), do: ErrorText.from(error)
end
