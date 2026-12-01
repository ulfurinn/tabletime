defmodule TableTime.ProdConfigTest do
  # config/prod.exs is compile-time config, so the tests never run with it.
  # Not async: one changes the log level.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  defp call(path) do
    force_ssl =
      Config.Reader.read!("config/prod.exs", env: :prod)[:table_time][TableTimeWeb.Endpoint][
        :force_ssl
      ]

    # As the kubelet calls it: plain HTTP, to the pod's IP.
    %{conn(:get, path) | host: "10.83.19.100"}
    |> Plug.SSL.call(Plug.SSL.init(force_ssl ++ [host: "tabletime.example.com"]))
  end

  # The kubelet takes a redirect to another host for a success, so a
  # redirected probe never reaches its check.
  test "probes aren't redirected to HTTPS" do
    for path <- ["/healthz", "/readyz"], do: refute(call(path).halted, path)
  end

  test "everything else is" do
    conn = call("/")
    assert conn.status == 301
    assert get_resp_header(conn, "location") == ["https://tabletime.example.com/"]
  end

  # The redirect comes before the endpoint's own logging, and the paths of the
  # calendar feeds are secrets.
  test "redirects aren't logged" do
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)

    log = capture_log(fn -> assert call("/ics/u/secret.ics").status == 301 end)
    refute log =~ "secret"
  end
end
