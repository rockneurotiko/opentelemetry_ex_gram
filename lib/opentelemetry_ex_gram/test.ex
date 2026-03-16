defmodule OpentelemetryExGram.Test do
  @moduledoc """
  Test helpers for asserting on OpenTelemetry spans produced by ExGram bots.

  Provides `setup/1,2` which wraps `OpentelemetryExGram.setup/1` with automatic
  cleanup: a telemetry handler is attached using `bot_name` as the span prefix,
  and an `on_exit` callback is registered to detach it when the test finishes.

  This avoids the need to manually track handler IDs or write `on_exit` teardown
  boilerplate in every test.

  ## Usage

  Call after `ExGram.Test.start_bot/3`, passing the returned `bot_name`:

      setup context do
        OtelTest.start()
        {bot_name, _} = ExGram.Test.start_bot(context, MyBot)
        OpentelemetryExGram.Test.setup(bot_name)
        {:ok, bot_name: bot_name}
      end

  With non-default options:

      setup context do
        OtelTest.start()
        {bot_name, _} = ExGram.Test.start_bot(context, MyBot)
        OpentelemetryExGram.Test.setup(bot_name, trace_middlewares: false)
        {:ok, bot_name: bot_name}
      end

  For a custom span prefix (not `bot_name`):

      setup context do
        OtelTest.start()
        {bot_name, _} = ExGram.Test.start_bot(context, MyBot)
        OpentelemetryExGram.Test.setup("MyPrefix", span_prefix: "MyPrefix")
        {:ok, bot_name: bot_name}
      end

  Or pass the prefix directly as opts:

      OpentelemetryExGram.Test.setup("MyPrefix", trace_requests: false)

  This will use `"MyPrefix"` as the span prefix and register cleanup for it.
  """

  @dialyzer {:nowarn_function, setup: 1, setup: 2}

  @doc """
  Sets up OpenTelemetry tracing for a test bot and registers automatic cleanup.

  Uses `name_or_prefix` as the `:span_prefix` (unless overridden in `opts`).
  Registers an `on_exit` callback via `ExUnit.Callbacks.on_exit/2` to detach
  the telemetry handler when the test exits.

  ## Parameters

  - `name_or_prefix` - The bot name atom or a custom prefix string/atom.
    Used as `:span_prefix` unless `opts` contains `:span_prefix`.
  - `opts` - Options forwarded to `OpentelemetryExGram.setup/1`. Supports
    `:span_prefix`, `:trace_polling`, `:trace_middlewares`, `:trace_requests`.

  ## Returns

  - `{:ok, handler_id}` on success
  - `{:error, reason}` if handler attachment fails
  """
  @spec setup(atom() | String.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def setup(name_or_prefix, opts \\ []) do
    opts = Keyword.put_new(opts, :span_prefix, name_or_prefix)

    case OpentelemetryExGram.setup(opts) do
      {:ok, handler_id} = result ->
        ExUnit.Callbacks.on_exit({OpentelemetryExGram.Test, handler_id}, fn ->
          OpentelemetryExGram.teardown(handler_id)
        end)

        result

      {:error, _} = error ->
        error
    end
  end
end
