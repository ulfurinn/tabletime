defmodule TableTime.Scheduling.Checks.CanEditSession do
  @moduledoc """
  A policy check: the actor may edit the session the record belongs to (its
  `session_id`), by the session's own `:update` policy. That makes the
  session's organisers (its host, the series owner of a night nobody hosts,
  and moderators) the organisers of its poll too.

      authorize_if TableTime.Scheduling.Checks.CanEditSession

  `Ash.can?/3` asks the session's policies without running anything.
  """

  use Ash.Policy.SimpleCheck

  alias TableTime.Scheduling.Session

  @impl true
  def describe(_opts), do: "actor can edit the session"

  @impl true
  def match?(actor, %{subject: %Ash.Changeset{} = changeset}, _opts) when not is_nil(actor) do
    with id when not is_nil(id) <- Ash.Changeset.get_attribute(changeset, :session_id),
         {:ok, session} <- Ash.get(Session, id, tenant: changeset.tenant, authorize?: false) do
      Ash.can?({session, :update}, actor, tenant: changeset.tenant)
    else
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false
end
