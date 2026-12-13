defmodule TableTime.Discord.MessageSync do
  @moduledoc """
  Keeps a record's own message in the booking channel as the record wants it:
  the part `TableTime.Discord.SessionSync` and `TableTime.Discord.PollSync`
  share.

  The record has `discord_message_id`, `discord_channel_id` and
  `discord_synced_version`, and the internal actions `:record_discord_ids`
  and `:mark_synced`.

  A message not posted yet is posted, with a nonce, and its IDs are kept as
  soon as Discord returns them. One posted is edited in place; when it's gone,
  or its channel is lost and the server was set up with another since, it's
  forgotten and posted again. A refusal from Discord is logged and not
  retried.
  """

  require Logger

  alias TableTime.Discord.API
  alias TableTime.Discord.Error

  @doc """
  Posts or edits the record's message.

  Options:
    * `:label`, what the record is called in the log (required);
    * `:post?`, whether to post a message not posted yet (default `true`);
    * `:on_post`, merged into the message when it's posted, such as a
      `message_reference` (default `%{}`).
  """
  @spec sync(struct(), map(), map(), keyword()) :: {:ok, struct()} | {:error, Error.t()}
  def sync(%{discord_message_id: nil} = record, guild, message, opts) do
    if Keyword.get(opts, :post?, true) do
      message =
        message
        |> Map.merge(Keyword.get(opts, :on_post, %{}))
        |> Map.merge(%{nonce: nonce(record), enforce_nonce: true})

      case API.create_message(guild.booking_channel_id, message) do
        {:ok, %{"id" => id}} ->
          {:ok,
           update!(record, guild, :record_discord_ids, %{
             discord_message_id: String.to_integer(id),
             discord_channel_id: guild.booking_channel_id
           })}

        {:error, error} ->
          refused(error, record, guild, opts[:label])
      end
    else
      # Never posted, and no longer worth it.
      {:ok, record}
    end
  end

  def sync(record, guild, message, opts) do
    case API.update_message(record.discord_channel_id, record.discord_message_id, message) do
      {:ok, _} ->
        {:ok, record}

      {:error, %Error{kind: :gone}} ->
        record |> forget(guild) |> sync(guild, message, opts)

      # The bot lost the channel, and the server was set up with another.
      {:error, %Error{kind: :permanent} = error}
      when record.discord_channel_id != guild.booking_channel_id ->
        with {:ok, record} <- refused(error, record, guild, opts[:label]),
             do: record |> forget(guild) |> sync(guild, message, opts)

      {:error, error} ->
        refused(error, record, guild, opts[:label])
    end
  end

  @doc "Deletes the record's message, if it has one. One already gone counts as deleted."
  @spec delete(struct(), map(), String.t()) :: {:ok, struct()} | {:error, Error.t()}
  def delete(%{discord_message_id: nil} = record, _guild, _label), do: {:ok, record}

  def delete(record, guild, label) do
    case API.delete_message(record.discord_channel_id, record.discord_message_id) do
      {:ok, _} -> {:ok, forget(record, guild)}
      {:error, %Error{kind: :gone}} -> {:ok, forget(record, guild)}
      {:error, error} -> refused(error, record, guild, label)
    end
  end

  defp forget(record, guild),
    do:
      update!(record, guild, :record_discord_ids, %{
        discord_message_id: nil,
        discord_channel_id: nil
      })

  @doc """
  Discord drops a message whose nonce it has seen in the last few minutes,
  so a retry after a lost response doesn't post it twice. The synced version
  only moves once a sync has succeeded.
  """
  @spec nonce(map(), term()) :: String.t()
  def nonce(record, content \\ nil) do
    key = {record.id, record.discord_synced_version, content}

    :crypto.hash(:sha256, :erlang.term_to_binary(key))
    |> binary_part(0, 15)
    |> Base.url_encode64()
  end

  @doc "Logs a refusal and carries on; an error worth retrying is returned."
  @spec refused(Error.t(), map(), map(), String.t()) :: {:ok, map()} | {:error, Error.t()}
  def refused(%Error{kind: :retry} = error, _record, _guild, _label), do: {:error, error}

  def refused(error, record, guild, label) do
    Logger.warning(
      "Discord refused to sync #{label} #{record.id} of guild #{guild.id}: " <>
        Exception.message(error)
    )

    {:ok, record}
  end

  @doc "Runs one of the record's internal actions."
  @spec update!(struct(), map(), atom(), map()) :: struct()
  def update!(record, guild, action, params) do
    record
    |> Ash.Changeset.for_update(action, params, tenant: guild, authorize?: false)
    |> Ash.update!()
  end
end
