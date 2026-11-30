defmodule TableTime.Accounts.User do
  @moduledoc """
  A Discord account. Users are global: one record however many guilds they're
  in. They're created on the fly, the first time someone logs in or interacts
  with the bot.
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshAuthentication]

  authentication do
    add_ons do
      log_out_everywhere do
        apply_on_password_change? true
      end
    end

    tokens do
      enabled? true
      token_resource TableTime.Accounts.Token
      signing_secret TableTime.Secrets
      store_all_tokens? true
      require_token_presence_for_authentication? true
    end
  end

  postgres do
    table "users"
    repo TableTime.Repo
  end

  # Members of a shared guild can see each other's names, but the feed token
  # and the personal time zone are only for the user themselves. Fields a
  # field policy refuses come back as `%Ash.ForbiddenField{}`.
  field_policies do
    field_policy_bypass :*, AshAuthentication.Checks.AshAuthenticationInteraction do
      authorize_if always()
    end

    field_policy [:ics_token, :timezone] do
      authorize_if expr(id == ^actor(:id))
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read]

    read :get_by_subject do
      description "Get a user by the subject claim in a JWT"
      argument :subject, :string, allow_nil?: false
      get? true
      prepare AshAuthentication.Preparations.FilterBySubject
    end

    create :upsert_from_discord do
      description """
      Finds or creates the user for a Discord account, refreshing their Discord
      profile. Called with what Discord sends along with an interaction.
      """

      accept [:discord_id, :username, :global_name, :avatar]
      upsert? true
      upsert_identity :unique_discord_id
      upsert_fields [:username, :global_name, :avatar, :updated_at]
    end

    update :set_timezone do
      accept [:timezone]
      validate {TableTime.Validations.TimeZone, attribute: :timezone}
    end

    update :rotate_ics_token do
      require_atomic? false
      change set_attribute(:ics_token, &TableTime.RandomToken.generate/0)
    end
  end

  policies do
    bypass AshAuthentication.Checks.AshAuthenticationInteraction do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if expr(id == ^actor(:id))
      authorize_if expr(exists(guilds.memberships, user_id == ^actor(:id)))
    end

    policy action([:set_timezone, :rotate_ics_token]) do
      authorize_if expr(id == ^actor(:id))
    end

    # `upsert_from_discord` has no policy, so only internal callers that pass
    # `authorize?: false` (the bot and the login flow) can run it.
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :discord_id, :integer do
      allow_nil? false
      public? true
    end

    attribute :username, :string do
      description "The Discord username (unique, lowercase)."
      allow_nil? false
      public? true
    end

    attribute :global_name, :string do
      description "The Discord display name, if the user has set one."
      public? true
    end

    attribute :avatar, :string do
      description "The Discord avatar hash."
      public? true
    end

    attribute :timezone, :string do
      description "Overrides the session's time zone when showing times to this user."
      public? true
    end

    attribute :ics_token, :string do
      allow_nil? false
      default &TableTime.RandomToken.generate/0
      sensitive? true
      # Public only so that the field policy below can cover it.
      public? true
    end

    timestamps()
  end

  relationships do
    has_many :guild_memberships, TableTime.Accounts.GuildMembership

    many_to_many :guilds, TableTime.Scheduling.Guild do
      through TableTime.Accounts.GuildMembership
      source_attribute_on_join_resource :user_id
      destination_attribute_on_join_resource :guild_id
    end
  end

  calculations do
    calculate :display_name, :string, expr(global_name || username)
  end

  identities do
    identity :unique_discord_id, [:discord_id]
    identity :unique_ics_token, [:ics_token]
  end
end
