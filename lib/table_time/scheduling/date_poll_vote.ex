defmodule TableTime.Scheduling.DatePollVote do
  @moduledoc """
  A member's vote for one day of a poll. Members may vote for several days;
  voting for the same day again takes the vote back (`toggle`).
  """

  use Ash.Resource,
    otp_app: :table_time,
    domain: TableTime.Scheduling,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Ash.Notifier.PubSub]

  require Ash.Query

  alias Ash.Error.Changes.InvalidArgument
  alias TableTime.Scheduling.{DatePoll, DatePollOption}

  postgres do
    table "date_poll_votes"
    repo TableTime.Repo

    references do
      reference :guild, on_delete: :delete
      reference :option, on_delete: :delete
      reference :user, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    # A generic action: it returns whatever `run` does (here `:voted` or
    # `:unvoted`) rather than a record, and can call other actions. With
    # `transaction? true` they all commit together, and their notifications
    # go out after the commit.
    action :toggle, :atom do
      description "Votes for the day, or takes the vote back if the actor already voted for it."
      constraints one_of: [:voted, :unvoted]
      argument :option_id, :uuid, allow_nil?: false
      transaction? true

      run fn input, context ->
        opts = [tenant: input.tenant, actor: context.actor, authorize?: false]
        toggle(input.arguments.option_id, opts)
      end
    end

    create :cast do
      description "Records the actor's vote; see `toggle`."
      accept [:option_id]
      change relate_actor(:user)
    end

    destroy :withdraw do
      description "Takes a vote back; see `toggle`."
    end
  end

  policies do
    # AshOban's own jobs.
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if always()
    end

    policy always() do
      authorize_if TableTime.Scheduling.Checks.GuildMember
    end

    policy action([:cast, :withdraw]) do
      forbid_if always()
    end
  end

  pub_sub do
    module Phoenix.PubSub
    name TableTime.PubSub
    prefix "guild"

    publish_all :create, [:guild_id, "sessions"]
    publish_all :update, [:guild_id, "sessions"]
    publish_all :destroy, [:guild_id, "sessions"]
  end

  multitenancy do
    strategy :attribute
    attribute :guild_id
  end

  attributes do
    uuid_v7_primary_key :id
    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :guild, TableTime.Scheduling.Guild do
      allow_nil? false
    end

    belongs_to :option, DatePollOption do
      allow_nil? false
      public? true
    end

    belongs_to :user, TableTime.Accounts.User do
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :unique_option_user, [:option_id, :user_id]
  end

  @doc false
  def toggle(option_id, opts) do
    with {:ok, option} <-
           Ash.get(DatePollOption, option_id, Keyword.take(opts, [:tenant, :authorize?])),
         # Locked, so that a vote and the poll's decision don't cross.
         {:ok, poll} <- lock_poll(option.poll_id, opts),
         {:ok, option} <- Ash.load(option, :started?, opts),
         :ok <- votable(poll, option),
         {:ok, result} <- flip(option, opts) do
      poll
      |> Ash.Changeset.for_update(:request_sync, %{}, opts)
      |> Ash.update!()

      {:ok, result}
    end
  end

  defp lock_poll(poll_id, opts) do
    DatePoll
    |> Ash.Query.filter(id == ^poll_id)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one(opts)
  end

  defp votable(%{status: :open}, %{started?: true}), do: refuse("That day has already started")
  defp votable(%{status: :open}, _option), do: :ok

  defp votable(_poll, _option), do: refuse("The vote is over")

  # Ash ends the message with a full stop of its own.
  defp refuse(message),
    do: {:error, InvalidArgument.exception(field: :option_id, message: message)}

  defp flip(option, opts) do
    user_id = opts[:actor].id

    __MODULE__
    |> Ash.Query.filter(option_id == ^option.id and user_id == ^user_id)
    |> Ash.read_one(opts)
    |> case do
      {:ok, nil} ->
        with {:ok, _} <- Ash.create(__MODULE__, %{option_id: option.id}, [action: :cast] ++ opts),
             do: {:ok, :voted}

      {:ok, vote} ->
        with :ok <- Ash.destroy(vote, [action: :withdraw] ++ opts), do: {:ok, :unvoted}

      error ->
        error
    end
  end
end
