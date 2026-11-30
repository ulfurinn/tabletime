defmodule TableTime.Scheduling.LateWarning do
  @moduledoc "The warning shown before a late change, on the web and in Discord."

  @spec text() :: String.t()
  def text do
    "People who follow this in their calendar app may not see this change in time. " <>
      "Discord will notify participants directly."
  end
end
