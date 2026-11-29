defmodule TableTimeWeb.PageControllerTest do
  use TableTimeWeb.ConnCase

  test "GET / shows the placeholder page with the database status", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ "Table Time"
    assert html =~ "Database connected (PostgreSQL"
  end

  test "the meeple icon is the favicon", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(<link rel="icon" type="image/svg+xml" href="/images/meeple.svg")

    assert conn |> recycle() |> get("/images/meeple.svg") |> response(200) =~ "Delapouite"
  end
end
