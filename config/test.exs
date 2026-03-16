import Config

config :ex_gram,
  token: "TOKEN",
  adapter: ExGram.Adapter.Test,
  json_engine: Jason,
  delete_webhook: true

config :opentelemetry,
  traces_exporter: :none,
  processors: [{OpenTelemetryTestProcessor, %{}}]
