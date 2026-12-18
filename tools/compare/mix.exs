defmodule Compare.MixProject do
  use Mix.Project

  def project do
    [
      app: :compare,
      version: "0.1.0",
      deps: [
        {:phoenix, "~> 1.8.0"},
        {:phoenix_live_view, "~> 1.2.0"},
        {:bandit, "~> 1.8"},
        {:jason, "~> 1.4"},
        {:exqlite, "~> 0.35"}
      ]
    ]
  end
end
