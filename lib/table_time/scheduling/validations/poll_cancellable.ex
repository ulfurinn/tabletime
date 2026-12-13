defmodule TableTime.Scheduling.Validations.PollCancellable do
  @moduledoc """
  Refuses to cancel the poll of a tentative session that's still on: it has
  no day without the poll. Its organiser picks one, or cancels the session,
  which cancels the poll too (`Changes.CancelOpenPoll`).
  """

  use Ash.Resource.Validation

  alias TableTime.Scheduling.Session

  @impl true
  def validate(changeset, _opts, _context) do
    session =
      Ash.get!(Session, changeset.data.session_id, tenant: changeset.tenant, authorize?: false)

    if session.tentative? and session.status == :scheduled,
      # Ash ends the message with a full stop of its own.
      do: {:error, field: :session_id, message: "Pick a day or cancel the session"},
      else: :ok
  end
end
