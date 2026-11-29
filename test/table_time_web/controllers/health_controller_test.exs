defmodule TableTimeWeb.HealthControllerTest do
  use TableTimeWeb.ConnCase

  test "GET /healthz answers without the browser pipeline", %{conn: conn} do
    conn = get(conn, ~p"/healthz")
    assert response(conn, 200) == "ok"
    assert get_resp_header(conn, "set-cookie") == []
  end

  test "GET /readyz checks the database", %{conn: conn} do
    assert conn |> get(~p"/readyz") |> response(200) == "ok"
  end
end
