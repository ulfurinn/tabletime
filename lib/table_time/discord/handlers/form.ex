defmodule TableTime.Discord.Handlers.Form do
  @moduledoc """
  The booking form, and the buttons that follow it: trying again after a
  mistake, and confirming or dropping a late change or a cancellation.

  A draft is used up by submitting it, so nothing happens twice.
  """

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Drafts
  alias TableTime.Discord.Handlers
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Scheduling.LateWarning

  @expired "That form expired. Run the command again."

  @inputs [
    %{id: "title", label: "Title", placeholder: "Game night"},
    %{id: "start", label: "Start", placeholder: "fri 19:00"},
    %{id: "end", label: "End", placeholder: "23:00 or +4h"},
    %{id: "capacity", label: "Capacity (empty for no limit)", required?: false, max: 5},
    %{id: "notes", label: "Notes", required?: false, long?: true, max: 4000}
  ]

  @doc "Keeps the draft and shows its form."
  def open(draft, %{guild: guild, actor: actor}),
    do: show(Drafts.put(actor.id, guild.id, draft), draft)

  @doc "The fields that the form's inputs have room for: Discord refuses to open it otherwise."
  def fitting(fields) do
    limits = Map.new(@inputs, &{&1.id, Map.get(&1, :max, Response.default_max())})

    Map.filter(fields, fn {id, value} ->
      not is_map_key(limits, id) or Payloads.fits?(value || "", limits[id])
    end)
  end

  def handle(%{custom_id: custom_id} = interaction, %{guild: guild, actor: actor} = context) do
    [action, key] = String.split(custom_id, ":", parts: 2)

    case action do
      "retry" ->
        with_draft(Drafts.fetch(key, actor.id, guild.id), &show(key, &1))

      "form" ->
        with_draft(Drafts.take(key, actor.id, guild.id), fn draft ->
          submit(update_in(draft.fields, &Map.merge(&1, interaction.fields)), context)
        end)

      "confirm" ->
        with_draft(Drafts.take(key, actor.id, guild.id), &confirm(&1, context))

      "discard" ->
        Drafts.take(key, actor.id, guild.id)
        Response.update("Nothing was changed.")
    end
  end

  defp with_draft({:ok, draft}, fun), do: fun.(draft)
  defp with_draft(:error, _fun), do: Response.message(@expired)

  defp show(key, draft) do
    title = if draft.intent == :book, do: "Book a session", else: "Change the session"

    inputs =
      for input <- @inputs,
          # Editing leaves out what doesn't fit in a form.
          draft.intent == :book or is_map_key(draft.fields, input.id),
          do: Map.put(input, :value, draft.fields[input.id])

    Response.modal("form:#{key}", title, inputs)
  end

  defp submit(draft, %{guild: guild, actor: actor} = context) do
    case run(draft, context, false) do
      {:ok, session} ->
        Response.message(done(draft, session))

      {:confirm, :late} ->
        key = Drafts.put(actor.id, guild.id, draft)

        Response.message(LateWarning.text(),
          buttons: [{"Change it anyway", "confirm:#{key}"}, {"Discard", "discard:#{key}"}]
        )

      {:invalid, message} ->
        key = Drafts.put(actor.id, guild.id, draft)
        Response.message(message, buttons: [{"Try again", "retry:#{key}"}])

      {:refused, message} ->
        Response.message(message)
    end
  end

  defp confirm(%{intent: :end_series} = draft, context) do
    {_ok_or_refused, message} = Handlers.Series.end_series(draft.series_id, context)
    Response.update(message)
  end

  defp confirm(draft, context) do
    case run(draft, context, true) do
      {:ok, session} -> Response.update(done(draft, session))
      {_invalid_or_refused, message} -> Response.update(message)
    end
  end

  defp run(%{intent: :book} = draft, context, _confirmed?),
    do: Booking.book(draft.fields, context)

  defp run(%{intent: :edit} = draft, context, confirmed?),
    do: Booking.edit(draft.session_id, draft.fields, context, confirmed?: confirmed?)

  defp run(%{intent: :cancel} = draft, context, _confirmed?),
    do: Booking.cancel(draft.session_id, context)

  # Says how the times were understood.
  defp done(draft, session) do
    verb = %{book: "Booked", edit: "Changed", cancel: "Cancelled"}[draft.intent]

    "#{verb}: #{session.title}, <t:#{DateTime.to_unix(session.starts_at)}:F> – " <>
      "<t:#{DateTime.to_unix(session.ends_at)}:t>."
  end
end
