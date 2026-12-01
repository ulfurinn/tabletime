defmodule TableTimeWeb.FeedComponents do
  @moduledoc "The links of calendar feeds."

  use Phoenix.Component

  attr :id, :string, required: true, doc: "the prefix of the links' DOM IDs"
  attr :links, :map, required: true, doc: "see `TableTimeWeb.Links`"

  def feed_links(assigns) do
    ~H"""
    <%!-- A plain link: <.link> doesn't take webcal. --%>
    <p><a href={@links.webcal} id={"#{@id}-webcal"} class="button">Add to your calendar app</a></p>
    <p>
      Or copy this link, for Proton / Outlook web and Google Calendar (“From URL”):
      <code
        id={"#{@id}-url"}
        class="feed-url"
      >{@links.https}</code>
    </p>
    """
  end
end
