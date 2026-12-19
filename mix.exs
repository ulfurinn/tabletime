defmodule TableTime.MixProject do
  use Mix.Project

  def project do
    [
      app: :table_time,
      version: "0.1.0",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      consolidate_protocols: Mix.env() != :dev
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {TableTime.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:tz, "~> 0.28.4"},
      {:toast, "~> 0.4.0"},
      {:simple_sat, "~> 0.1"},
      # Pinned to master: the last release (0.10) predates Elixir 1.20 and
      # `Nostrum.Bot`. Only the gateway is used; REST goes through Req.
      {:nostrum, github: "Kraigie/nostrum", ref: "2753431569411f539a0252dcf232e0639098e655"},
      {:sourceror, "~> 1.8"},
      {:oban, "~> 2.0"},
      {:ash_authentication_phoenix, "~> 2.0"},
      {:ash_authentication, "~> 4.0"},
      {:ash_state_machine, "~> 0.3"},
      {:ash_oban, "~> 0.10"},
      {:ash_phoenix, "~> 2.0"},
      {:ash_postgres, "~> 2.0"},
      {:ash, "~> 3.0"},
      {:ulfstack, [github: "ulfurinn/ulfstack", override: true, only: [:dev], runtime: false]},
      {:igniter, "~> 0.6", only: [:dev, :test]},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.6", only: [:dev, :test], runtime: false},
      # Not on Hex, and without releases.
      {:llamex,
       github: "dmitriid/llamex",
       ref: "1953a8d0a375c982848390cd000ae2a184e0e686",
       only: [:dev, :test],
       runtime: false},
      {:phoenix, "~> 1.8.17"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      # A second opinion on the calendar feeds. It parses them; `TableTime.Feeds.ICS` writes them.
      {:ical, "~> 3.2", only: :test},
      {:phoenix_live_dashboard, "~> 0.9.0"},
      {:swoosh, "~> 1.16"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:libcluster, "~> 3.6"},
      {:bandit, "~> 1.5"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ash.setup", "assets.setup", "assets.build", "run priv/repo/seeds.exs"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ash.setup --quiet", "test"],
      "assets.setup": ["cmd --cd assets pnpm install"],
      "assets.build": ["compile", "cmd --cd assets node build.mjs"],
      "assets.deploy": [
        "compile",
        "cmd --cd assets node build.mjs --deploy",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "credo",
        "test"
      ]
    ]
  end
end
