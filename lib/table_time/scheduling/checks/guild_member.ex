defmodule TableTime.Scheduling.Checks.GuildMember do
  @moduledoc """
  A policy check: the actor is a member of the guild the request is scoped
  to (its tenant), and the bot is still in it. With `moderator?: true`, the actor must also be allowed
  to manage events there.

      authorize_if TableTime.Scheduling.Checks.GuildMember
      authorize_if {TableTime.Scheduling.Checks.GuildMember, moderator?: true}

  It's a simple check: it looks only at the actor and the request, never at
  the records, so it either allows or refuses the whole request.
  """

  use Ash.Policy.SimpleCheck

  require Ash.Query

  alias TableTime.Accounts.GuildMembership

  @impl true
  def describe(opts) do
    if opts[:moderator?],
      do: "actor manages events in the tenant guild",
      else: "actor is a member of the tenant guild"
  end

  @impl true
  def match?(%TableTime.Accounts.User{id: user_id}, %{subject: subject}, opts) do
    case tenant(subject) do
      nil ->
        false

      guild_id ->
        GuildMembership
        |> Ash.Query.filter(user_id == ^user_id and guild_id == ^guild_id and guild.active?)
        |> then(fn query ->
          if opts[:moderator?], do: Ash.Query.filter(query, manage_events?), else: query
        end)
        |> Ash.exists?(authorize?: false)
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp tenant(%{to_tenant: tenant}) when not is_nil(tenant), do: tenant
  defp tenant(%{tenant: nil}), do: nil
  defp tenant(%{tenant: tenant, resource: resource}), do: Ash.ToTenant.to_tenant(tenant, resource)
  defp tenant(_), do: nil
end
