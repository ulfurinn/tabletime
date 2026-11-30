defmodule TableTime.RuntimeConfigTest do
  # Reads config/runtime.exs as a prod release would. It changes OS env vars,
  # so it can't run concurrently with other tests.
  use ExUnit.Case, async: false

  @prod_env %{
    "DATABASE_URL" => "ecto://u:p@db/table_time",
    "SECRET_KEY_BASE" => String.duplicate("a", 64),
    "TOKEN_SIGNING_SECRET" => "token",
    "PHX_HOST" => "tabletime.example.com"
  }

  defp prod_config(env) do
    env = Map.merge(@prod_env, env)

    vars =
      Map.keys(env) ++
        ~w(BOT_ENABLED CLUSTER_SERVICE COMMAND_SCOPE DEV_GUILD_IDS PHX_ALLOWED_HOSTS DATABASE_CA_CERT)

    saved = Map.new(vars, &{&1, System.get_env(&1)})

    try do
      Enum.each(vars, &System.delete_env/1)
      System.put_env(Enum.reject(env, fn {_, v} -> is_nil(v) end))
      Config.Reader.read!("config/runtime.exs", env: :prod)[:table_time]
    after
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)
    end
  end

  describe "Oban queues" do
    test "a web node runs everything except the discord queue" do
      config = prod_config(%{})
      refute config[:bot_enabled?]
      assert config[Oban][:queues] == [default: 10]
    end

    test "the bot node runs only the discord queue" do
      config = prod_config(%{"BOT_ENABLED" => "true"})
      assert config[:bot_enabled?]
      assert config[Oban][:queues] == [discord: 5]
    end
  end

  describe "slash commands" do
    test "are global by default" do
      assert prod_config(%{})[:discord_commands] == [scope: :global, guild_ids: []]
    end

    test "can be registered per server" do
      config = prod_config(%{"COMMAND_SCOPE" => "guilds", "DEV_GUILD_IDS" => "1, 2"})
      assert config[:discord_commands] == [scope: :guilds, guild_ids: [1, 2]]
    end
  end

  describe "clustering" do
    test "finds the other pods through the headless service" do
      config = prod_config(%{"CLUSTER_SERVICE" => "tabletime-headless"})

      assert [k8s: topology] = config[:cluster_topologies]
      assert topology[:strategy] == Cluster.Strategy.Kubernetes.DNS
      assert topology[:config][:service] == "tabletime-headless"
      assert topology[:config][:application_name] == "table_time"
    end

    test "is off without a service" do
      assert prod_config(%{})[:cluster_topologies] == []
    end
  end

  describe "hosts" do
    test "the URL host comes from PHX_HOST and is the only allowed origin by default" do
      endpoint = prod_config(%{})[TableTimeWeb.Endpoint]
      assert endpoint[:url] == [host: "tabletime.example.com", port: 443, scheme: "https"]
      assert endpoint[:check_origin] == ["//tabletime.example.com"]
    end

    test "PHX_ALLOWED_HOSTS lists several hosts for a domain move" do
      endpoint =
        prod_config(%{"PHX_ALLOWED_HOSTS" => "old.example.com, tabletime.example.com"})[
          TableTimeWeb.Endpoint
        ]

      assert endpoint[:check_origin] == ["//old.example.com", "//tabletime.example.com"]
    end
  end

  describe "database TLS" do
    test "is off without a CA certificate" do
      assert prod_config(%{})[TableTime.Repo][:ssl] == false
    end

    test "verifies the server against DATABASE_CA_CERT" do
      repo = prod_config(%{"DATABASE_CA_CERT" => "/etc/postgres-ca/ca.crt"})[TableTime.Repo]
      assert repo[:ssl] == [verify: :verify_peer, cacertfile: "/etc/postgres-ca/ca.crt"]
    end
  end
end
