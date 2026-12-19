defmodule TableTime.Discord.Handlers.Prompt do
  @moduledoc """
  The buttons on the question about an event made by hand. The event's
  creator answers, or a moderator; the prompt's own sync then changes the
  message.
  """

  alias TableTime.Discord.ErrorText
  alias TableTime.Discord.Response
  alias TableTime.Scheduling

  @answered "That's been answered already."

  def handle(%{custom_id: "prompt:dismiss:" <> id}, %{guild: guild, actor: actor}) do
    case answer(id, &Scheduling.dismiss_event_prompt/2, guild, actor) do
      {:ok, _} -> Response.message("OK, I'll leave it alone.")
      {:error, error} -> Response.message(error_text(error))
    end
  end

  def handle(%{custom_id: "prompt:manage:" <> id}, %{guild: guild, actor: actor}) do
    case answer(id, &Scheduling.request_event_adoption/2, guild, actor) do
      {:ok, _} -> Response.message("Setting it up…")
      {:error, error} -> Response.message(error_text(error))
    end
  end

  def handle(%{custom_id: "prompt:dismiss_list:" <> id}, %{guild: guild, actor: actor}) do
    opts = [actor: actor, tenant: guild]

    with {:ok, list} <- Scheduling.get_prompt_list(id, opts),
         {:ok, _} <- Scheduling.dismiss_prompt_list(list, opts) do
      Response.message("OK, I'll leave them alone.")
    else
      {:error, error} -> Response.message(error_text(error))
    end
  end

  defp answer(id, act, guild, actor) do
    opts = [actor: actor, tenant: guild]

    with {:ok, prompt} <- Scheduling.get_event_prompt(id, opts), do: act.(prompt, opts)
  end

  defp error_text(%Ash.Error.Invalid{}), do: @answered
  defp error_text(error), do: ErrorText.from(error)
end
