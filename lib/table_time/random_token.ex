defmodule TableTime.RandomToken do
  @moduledoc """
  Unguessable URL-safe tokens, such as the secret part of ICS feed URLs.
  """

  @doc "A random 32-byte token, URL-safe Base64 without padding."
  @spec generate() :: String.t()
  def generate do
    32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  end
end
