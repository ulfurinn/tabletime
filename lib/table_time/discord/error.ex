defmodule TableTime.Discord.Error do
  @moduledoc """
  A failed Discord REST call.

    * `:retry` - a rate limit, a server error or a lost connection
    * `:gone` - the object doesn't exist (any more)
    * `:permanent` - refused; the same call will be refused again
  """

  defexception [:kind, :status, :code, :detail, :retry_after]

  @type t :: %__MODULE__{
          kind: :retry | :gone | :permanent,
          status: pos_integer() | nil,
          code: integer() | nil,
          detail: String.t() | nil,
          retry_after: pos_integer() | nil
        }

  @impl true
  def message(%{status: nil, detail: detail}), do: "couldn't reach Discord: #{detail}"

  def message(error),
    do: "Discord answered #{error.status} (code #{inspect(error.code)}): #{error.detail}"

  @doc "The error for a response that isn't a success."
  @spec from_response(Req.Response.t()) :: t()
  def from_response(%Req.Response{status: status, body: body}) do
    body = if is_map(body), do: body, else: %{}

    %__MODULE__{
      kind: kind(status),
      status: status,
      code: body["code"],
      detail: body["message"],
      retry_after: retry_after(body["retry_after"])
    }
  end

  @doc "The error for a call that got no response."
  @spec from_exception(Exception.t()) :: t()
  def from_exception(exception),
    do: %__MODULE__{kind: :retry, detail: Exception.message(exception)}

  defp kind(429), do: :retry
  defp kind(404), do: :gone
  defp kind(status) when status >= 500, do: :retry
  defp kind(_status), do: :permanent

  defp retry_after(seconds) when is_number(seconds), do: max(ceil(seconds), 1)
  defp retry_after(_), do: nil
end
