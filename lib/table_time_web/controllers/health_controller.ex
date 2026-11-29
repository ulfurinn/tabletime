defmodule TableTimeWeb.HealthController do
  @moduledoc """
  Probe endpoints. `/healthz` (liveness) only says the node is up, so a
  database outage doesn't restart every pod. `/readyz` (readiness) also needs
  the database.
  """
  use TableTimeWeb, :controller

  def live(conn, _params), do: send_resp(conn, 200, "ok")

  def ready(conn, _params) do
    case TableTime.Health.database() do
      {:ok, _version} -> send_resp(conn, 200, "ok")
      {:error, _} -> send_resp(conn, 503, "database unavailable")
    end
  end
end
