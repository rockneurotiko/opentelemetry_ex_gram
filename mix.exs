defmodule OpentelemetryExGram.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/rockneurotiko/opentelemetry_ex_gram"

  def project do
    [
      app: :opentelemetry_ex_gram,
      version: @version,
      description: description(),
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      source_url: @source_url,
      deps: deps(),
      dialyzer: dialyzer(),
      package: package(),
      docs: docs()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp dialyzer do
    [
      plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
      plt_add_apps: [:iex, :mix]
    ]
  end

  defp package do
    [
      maintainers: ["Miguel Garcia / Rock Neurotiko"],
      licenses: ["Beerware"],
      links: %{"GitHub" => "https://github.com/rockneurotiko/opentelemetry_ex_gram"},
      files: ~w(lib mix.exs README.md LICENSE)
    ]
  end

  defp description do
    "Trace ExGram bots with OpenTelemetry."
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:ex_gram, "~> 0.63"},
      {:opentelemetry_api, "~> 1.2"},
      {:opentelemetry_telemetry, "~> 1.1"},
      {:opentelemetry_process_propagator, "~> 0.3"},
      # Testing
      {:jason, "~> 1.2", only: [:dev, :test]},
      {:opentelemetry_test_processor, "~> 0.1", only: :test},
      # Development
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false, warn_if_outdated: true},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:quokka, "~> 2.12", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false, warn_if_outdated: true}
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: @version,
      source_url: @source_url,
      skip_undefined_reference_warnings_on: ["CHANGELOG.md"],
      extras: ["README.md", "LICENSE"]
    ]
  end
end
