defmodule TableTime.Discord.Handlers.Form do
  @moduledoc """
  The forms for booking a session and starting a series, and the buttons that
  follow them: trying again after a mistake, and confirming or dropping a late
  change or a cancellation.

  A draft is used up by submitting it, so nothing happens twice.
  """

  alias TableTime.Discord.Booking
  alias TableTime.Discord.Drafts
  alias TableTime.Discord.Handlers
  alias TableTime.Discord.Identity
  alias TableTime.Discord.Payloads
  alias TableTime.Discord.Response
  alias TableTime.Discord.SeriesInput
  alias TableTime.Discord.TimeInput
  alias TableTime.Scheduling
  alias TableTime.Scheduling.LateWarning
  alias TableTime.Scheduling.Recurrence
  alias TableTimeWeb.Links

  @expired "That form expired. Run the command again."

  @capacity %{id: "capacity", label: "Capacity (empty for no limit)", required?: false, max: 5}

  @session_inputs [
    %{id: "title", label: "Title", placeholder: "Game night"},
    %{id: "start", label: "Start", placeholder: "fri 19:00"},
    %{id: "end", label: "End", placeholder: "23:00 or +4h"},
    @capacity,
    %{id: "notes", label: "Notes", required?: false, long?: true, max: 4000}
  ]

  @series_inputs [
    %{id: "title", label: "Title", placeholder: "Board game night"},
    %{id: "time", label: "Time", placeholder: "19:00–23:00", max: 40},
    %{
      id: "first",
      label: "First night (empty: the next one)",
      placeholder: "tue or 15 dec",
      required?: false,
      max: 40
    },
    @capacity,
    %{id: "notes", label: "Description", required?: false, long?: true, max: 4000}
  ]

  @last %{
    id: "last",
    label: "Last night (empty: no end)",
    placeholder: "15 jun",
    required?: false,
    max: 40
  }

  @titles %{
    book: "Book a session",
    edit: "Change the session",
    new_series: "Start a series",
    edit_series: "Change the series"
  }

  # Inputs that only mean something together: one changed sends both.
  @together [["start", "end"]]

  @doc """
  Keeps the draft and shows its form. What the form is filled in with is
  remembered, so that only what's changed in it is saved: someone else's
  change to another field meanwhile stays.
  """
  def open(draft, %{guild: guild, actor: actor}) do
    draft = prefill(draft)
    show(Drafts.put(actor.id, guild.id, draft), draft)
  end

  @doc """
  Sends a draft as if its form had been sent as it's filled in: for what's
  typed as command options. A mistake opens the form with the draft in it.
  """
  def send_typed(draft, context), do: draft |> prefill() |> submit(context)

  # Unless it's given: then only what differs from it is saved.
  defp prefill(%{prefilled: _} = draft), do: draft

  defp prefill(draft) do
    ids = Enum.map(inputs(draft.intent), & &1.id)
    Map.put(draft, :prefilled, Map.take(draft.fields, ids))
  end

  @doc "The fields that the form's inputs have room for: Discord refuses to open it otherwise."
  def fitting(fields, intent \\ :edit) do
    limits = Map.new(inputs(intent), &{&1.id, Map.get(&1, :max, Response.default_max())})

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

  defp inputs(intent) when intent in [:book, :edit], do: @session_inputs
  defp inputs(:new_series), do: @series_inputs

  defp inputs(:edit_series),
    do: Enum.map(@series_inputs, &if(&1.id == "first", do: @last, else: &1))

  defp show(key, draft) do
    inputs =
      for input <- inputs(draft.intent),
          # Editing leaves out what doesn't fit in a form.
          draft.intent in [:book, :new_series] or is_map_key(draft.fields, input.id),
          do: Map.put(input, :value, draft.fields[input.id])

    Response.modal("form:#{key}", @titles[draft.intent], inputs)
  end

  defp submit(draft, %{guild: guild, actor: actor} = context) do
    case run(draft, context, false) do
      {:ok, record} ->
        Response.message(done(draft, record, context))

      {:confirm, :late} ->
        key = Drafts.put(actor.id, guild.id, draft)

        Response.message(LateWarning.text(),
          buttons: [{"Change it anyway", "confirm:#{key}"}, {"Discard", "discard:#{key}"}]
        )

      {:confirm, {:late, nights}} ->
        key = Drafts.put(actor.id, guild.id, draft)
        lines = for night <- nights, do: "- <t:#{DateTime.to_unix(night.starts_at)}:F>"

        Response.message(Enum.join([LateWarning.text() | lines], "\n"),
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
      {:ok, record} -> Response.update(done(draft, record, context))
      {_invalid_or_refused, message} -> Response.update(message)
    end
  end

  defp run(%{intent: :book} = draft, context, _confirmed?),
    do: Booking.book(draft.fields, context)

  defp run(%{intent: :edit} = draft, context, confirmed?),
    do: Booking.edit(draft.session_id, changed(draft), context, confirmed?: confirmed?)

  defp run(%{intent: :cancel} = draft, context, _confirmed?),
    do: Booking.cancel(draft.session_id, context)

  defp run(%{intent: :new_series} = draft, context, _confirmed?),
    do: SeriesInput.create(Map.merge(draft.fields, with_host(draft, context)), context)

  defp run(%{intent: :edit_series} = draft, context, confirmed?) do
    fields = Map.merge(changed(draft), with_host(draft, context))
    SeriesInput.edit(draft.series_id, fields, context, confirmed?: confirmed?)
  end

  # The fields, without the form's inputs that are as they were filled in.
  defp changed(%{prefilled: prefilled, fields: fields}) do
    same? = &((fields[&1] || "") == (prefilled[&1] || ""))

    unchanged =
      for id <- Map.keys(prefilled),
          same?.(id),
          # One of a pair changed sends both.
          not Enum.any?(@together, &(id in &1 and not Enum.all?(&1, same?))),
          do: id

    Map.drop(fields, unchanged)
  end

  defp changed(draft), do: draft.fields

  # A host picked in the command is added to Table Time once the form is sent.
  defp with_host(%{host_member: member}, %{guild: guild}) when member != nil,
    do: %{"host" => Identity.actor(guild, member).id}

  defp with_host(_draft, _context), do: %{}

  # Says how the rule and times were understood.
  defp done(%{intent: :new_series}, series, %{guild: guild}) do
    series = Ash.load!(series, :next_night_at, tenant: guild, authorize?: false)
    ends = Time.add(series.start_time, series.duration_minutes, :minute)

    first =
      case series.next_night_at do
        nil -> "no nights booked yet"
        at -> "first night <t:#{DateTime.to_unix(at)}:D>"
      end

    "Started “#{Payloads.truncate(series.title, 80)}”: #{Recurrence.describe(series.recurrence)}, " <>
      "#{TimeInput.format_time_range(series.start_time, ends)}, #{first}.\n" <>
      Links.series(series, guild)
  end

  defp done(%{intent: :edit_series} = draft, series, %{guild: guild}) do
    from = draft.fields["from"]

    night =
      series.id
      |> Scheduling.list_series_nights!(tenant: guild, authorize?: false)
      |> Enum.find(&(Date.to_iso8601(&1.occurrence_date) == from))

    when_text =
      if night,
        do: "<t:#{DateTime.to_unix(night.starts_at)}:D>",
        else: Calendar.strftime(Date.from_iso8601!(from), "%a %-d %b")

    "Changed “#{Payloads.truncate(series.title, 80)}” from #{when_text}."
  end

  # Says how the times were understood.
  defp done(draft, session, _context) do
    verb = %{book: "Booked", edit: "Changed", cancel: "Cancelled"}[draft.intent]

    "#{verb}: #{session.title}, <t:#{DateTime.to_unix(session.starts_at)}:F> – " <>
      "<t:#{DateTime.to_unix(session.ends_at)}:t>."
  end
end
