defmodule TableTimeWeb.VenueLive.Index do
  @moduledoc """
  A guild's venues. Any member can add one; moderators can edit them and
  merge duplicates (the duplicate's sessions move to the kept venue).
  """

  use TableTimeWeb, :live_view

  alias TableTime.Scheduling
  alias TableTime.Scheduling.Venue

  on_mount {TableTimeWeb.LiveUserAuth, :live_user_required}
  on_mount TableTimeWeb.GuildScope

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(
        TableTime.PubSub,
        Scheduling.topic(socket.assigns.current_guild, :venues)
      )
    end

    {:ok,
     socket
     |> assign(page_title: "Venues", editing: nil, merging: nil)
     |> assign_new_form()
     |> load_venues()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      current_guild={@current_guild}
      guilds={@guilds}
      moderator?={@moderator?}
    >
      <.header>Venues</.header>

      <ul id="venues" class="venue-list">
        <li :if={@venues == []}>No venues yet.</li>
        <li :for={venue <- @venues} id={"venue-#{venue.id}"}>
          <%= cond do %>
            <% @editing && @editing.id == venue.id -> %>
              <.form
                for={@edit_form}
                id="edit-venue-form"
                phx-submit="update"
                phx-change="validate_edit"
              >
                <.input field={@edit_form[:name]} label="Name" />
                <.input field={@edit_form[:address]} label="Address" />
                <.button variant="primary" id="save-venue">Save</.button>
                <.button type="button" phx-click="close" id="close-edit">Cancel</.button>
              </.form>
            <% @merging && @merging.id == venue.id -> %>
              <form id="merge-venue-form" phx-submit="merge">
                <.input
                  name="into_id"
                  id="merge-into"
                  type="select"
                  label={"Merge “#{venue.name}” into"}
                  value=""
                  options={for v <- @venues, v.id != venue.id, do: {v.name, v.id}}
                />
                <p>Its sessions move there, and “{venue.name}” is deleted.</p>
                <.button variant="primary" id="confirm-merge">Merge</.button>
                <.button type="button" phx-click="close" id="close-merge">Cancel</.button>
              </form>
            <% true -> %>
              <strong>{venue.name}</strong>
              <span :if={venue.address} class="address">{venue.address}</span>
              <span :if={@moderator?} class="actions">
                <.button phx-click="edit" phx-value-id={venue.id} id={"edit-#{venue.id}"}>Edit</.button>
                <.button
                  :if={length(@venues) > 1}
                  phx-click="start_merge"
                  phx-value-id={venue.id}
                  id={"merge-#{venue.id}"}
                >
                  Merge…
                </.button>
              </span>
          <% end %>
        </li>
      </ul>

      <h2>Add a venue</h2>
      <.form for={@form} id="venue-form" phx-change="validate" phx-submit="create">
        <.input field={@form[:name]} label="Name" />
        <.input field={@form[:address]} label="Address (optional)" />
        <.button variant="primary" id="add-venue">Add venue</.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def handle_event("validate", %{"venue" => params}, socket) do
    {:noreply, assign(socket, form: AshPhoenix.Form.validate(socket.assigns.form, params))}
  end

  def handle_event("create", %{"venue" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
      {:ok, _venue} ->
        {:noreply,
         socket |> put_flash(:info, "Venue added.") |> assign_new_form() |> load_venues()}

      {:error, form} ->
        {:noreply, assign(socket, form: form)}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    venue = find(socket, id)

    form =
      AshPhoenix.Form.for_update(venue, :update,
        as: "edit_venue",
        actor: actor(socket),
        tenant: tenant(socket)
      )

    {:noreply, assign(socket, editing: venue, merging: nil, edit_form: to_form(form))}
  end

  def handle_event("validate_edit", %{"edit_venue" => params}, socket) do
    {:noreply,
     assign(socket, edit_form: AshPhoenix.Form.validate(socket.assigns.edit_form, params))}
  end

  def handle_event("update", %{"edit_venue" => params}, socket) do
    case AshPhoenix.Form.submit(socket.assigns.edit_form, params: params) do
      {:ok, _} -> {:noreply, socket |> assign(editing: nil) |> load_venues()}
      {:error, form} -> {:noreply, assign(socket, edit_form: form)}
    end
  end

  def handle_event("start_merge", %{"id" => id}, socket) do
    {:noreply, assign(socket, merging: find(socket, id), editing: nil)}
  end

  def handle_event("merge", %{"into_id" => into_id}, socket) do
    case Scheduling.merge_venue(socket.assigns.merging, into_id,
           actor: actor(socket),
           tenant: tenant(socket)
         ) do
      :ok ->
        {:noreply,
         socket |> put_flash(:info, "Venues merged.") |> assign(merging: nil) |> load_venues()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Couldn't merge: #{Exception.message(error)}")}
    end
  end

  def handle_event("close", _params, socket) do
    {:noreply, assign(socket, editing: nil, merging: nil)}
  end

  @impl true
  def handle_info(%Ash.Notifier.Notification{}, socket), do: {:noreply, load_venues(socket)}

  defp assign_new_form(socket) do
    form =
      AshPhoenix.Form.for_create(Venue, :create,
        as: "venue",
        actor: actor(socket),
        tenant: tenant(socket)
      )

    assign(socket, form: to_form(form))
  end

  defp load_venues(socket) do
    venues =
      Scheduling.list_venues!(
        actor: actor(socket),
        tenant: tenant(socket),
        query: [sort: [name: :asc]]
      )

    assign(socket, venues: venues)
  end

  defp find(socket, id), do: Enum.find(socket.assigns.venues, &(&1.id == id))
  defp actor(socket), do: socket.assigns.current_user
  defp tenant(socket), do: socket.assigns.current_guild
end
