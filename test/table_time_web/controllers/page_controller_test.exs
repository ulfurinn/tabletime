defmodule TableTimeWeb.PageControllerTest do
  use TableTimeWeb.ConnCase

  test "GET / shows the placeholder page with the database status", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ "Table Time"
    assert html =~ "Database connected (PostgreSQL"
  end
end
