defmodule TableTimeWeb.PageController do
  use TableTimeWeb, :controller

  def home(conn, _params) do
    render(conn, :home, database: TableTime.Health.database())
  end
end
