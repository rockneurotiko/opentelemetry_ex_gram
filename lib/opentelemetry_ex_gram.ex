defmodule OpentelemetryExGram do
  @moduledoc """
  Optional OpenTelemetry integration for ExGram.

  Attaches to ExGram's `:telemetry` events and creates OpenTelemetry spans for:

  - Update processing (`ExGram.update`)
  - Handler execution (`ExGram.handler`)
  - Per-middleware execution (`ExGram.middleware`)
  - Polling cycles (`ExGram.polling`)
  - Outbound Telegram API requests (`ExGram.request`)

  ## Setup

  Call `setup/1` once, before starting your bots, typically in `Application.start/2`:

      def start(_type, _args) do
        OpentelemetryExGram.setup()

        children = [ExGram, {MyBot, [method: :polling, token: token]}]
        Supervisor.start_link(children, strategy: :one_for_one)
      end

  With options:

      OpentelemetryExGram.setup(
        span_prefix: "MyBot",       # span name prefix (default: "ExGram")
        trace_polling: false,        # disable polling spans (default: true)
        trace_middlewares: false,     # disable per-middleware spans (default: true)
        trace_requests: true         # trace outbound Telegram API calls (default: true)
      )

  ## Requirements

  Add these dependencies to your `mix.exs`:

      {:opentelemetry_api, "~> 1.2"},
      {:opentelemetry_telemetry, "~> 1.1"},
      {:opentelemetry, "~> 1.3"}    # the SDK, in your application

  ## Span Hierarchy

  A typical update produces the following span tree:

      ExGram.update          (root - wraps middleware pipeline + handler spawn)
        ExGram.middleware    (one child per middleware, runs in dispatcher process)
        ExGram.handler       (child - runs in spawned process for :async mode)
          ExGram.request     (grandchild - each outbound Telegram API call)

  ## Context Propagation

  OTel context is propagated automatically across all process boundaries:

  - `GenServer.call/cast` boundaries (polling -> dispatcher, webhook -> dispatcher)
  - `spawn/1` boundaries (dispatcher -> async handler process)

  No extra configuration is required for context propagation.
  """

  @tracer_id __MODULE__

  @type setup_opts :: [
          span_prefix: String.t(),
          trace_polling: boolean(),
          trace_middlewares: boolean(),
          trace_requests: boolean()
        ]

  @doc """
  Attaches OpenTelemetry span handlers to ExGram's telemetry events.

  Call this once during application startup, before bots are started.

  ## Options

  - `:span_prefix` - Prefix for all span names. Default: `"ExGram"`.
  - `:trace_id` - Custom tracer ID for telemetry spans. Default: `OpentelemetryExGram`.
  - `:trace_polling` - Whether to create spans for polling cycles. Default: `true`.
  - `:trace_middlewares` - Whether to create spans for each middleware. Default: `true`.
  - `:trace_requests` - Whether to create spans for outbound Telegram API calls. Default: `true`.

  ## Returns

  - `{:ok, handler_id}` on success — `handler_id` can be passed to `teardown/1`
  - `{:error, reason}` if telemetry handler attachment fails (e.g. `{:error, :already_exists}`)
  """
  @spec setup(setup_opts()) :: {:ok, term()} | {:error, term()}
  def setup(opts \\ []) do
    config = build_config(opts)
    events = build_event_list(config)
    handler_id = {__MODULE__, :events, config.span_prefix}

    case :telemetry.attach_many(handler_id, events, &__MODULE__.handle_event/4, config) do
      :ok -> {:ok, handler_id}
      {:error, _} = error -> error
    end
  end

  @doc """
  Detaches the telemetry handler previously registered by `setup/1`.

  Accepts the handler ID returned by `setup/1`, a `span_prefix` keyword, or a
  prefix string/atom directly.

  ## Examples

      # Using the handler ID returned by setup/1:
      {:ok, handler_id} = OpentelemetryExGram.setup(span_prefix: "MyBot")
      OpentelemetryExGram.teardown(handler_id)

      # Using the span_prefix keyword:
      OpentelemetryExGram.teardown(span_prefix: "MyBot")

      # Using the prefix directly:
      OpentelemetryExGram.teardown("MyBot")

  ## Returns

  - `:ok` if the handler was detached
  - `{:error, :not_found}` if no handler with that ID exists
  """
  @spec teardown(term() | String.t() | atom() | keyword()) :: :ok | {:error, :not_found}
  def teardown({__MODULE__, :events, _prefix} = handler_id) do
    :telemetry.detach(handler_id)
  end

  def teardown(opts) when is_list(opts) do
    prefix = Keyword.get(opts, :span_prefix, "ExGram")
    :telemetry.detach({__MODULE__, :events, prefix})
  end

  def teardown(prefix) when is_binary(prefix) or is_atom(prefix) do
    :telemetry.detach({__MODULE__, :events, prefix})
  end

  @doc false
  def handle_event(event, measurements, metadata, config)

  # --- Update ---

  def handle_event([:ex_gram, :update, :start], _measurements, metadata, config) do
    attach_parent()

    attributes =
      maybe_put(
        %{"ex_gram.bot" => metadata.bot},
        "ex_gram.update_id",
        get_in(metadata, [:update, Access.key(:update_id)])
      )

    OpentelemetryTelemetry.start_telemetry_span(
      config.tracer_id,
      "#{config.span_prefix}.update",
      metadata,
      %{attributes: attributes, kind: :server}
    )
  end

  def handle_event([:ex_gram, :update, :stop], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    if metadata[:halted] do
      OpenTelemetry.Span.set_attribute(ctx, "ex_gram.halted", true)
    end

    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  def handle_event([:ex_gram, :update, :exception], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    OpenTelemetry.Span.set_status(
      ctx,
      OpenTelemetry.status(:error, format_reason(metadata.reason))
    )

    record_exception(ctx, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  # --- Handler ---

  def handle_event([:ex_gram, :handler, :start], _measurements, metadata, config) do
    attach_parent()

    attributes =
      %{
        "ex_gram.bot" => metadata.bot,
        "ex_gram.handler" => inspect(metadata.handler)
      }

    OpentelemetryTelemetry.start_telemetry_span(
      config.tracer_id,
      "#{config.span_prefix}.handler",
      metadata,
      %{attributes: attributes, kind: :internal}
    )
  end

  def handle_event([:ex_gram, :handler, :stop], _measurements, metadata, config) do
    OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  def handle_event([:ex_gram, :handler, :exception], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    OpenTelemetry.Span.set_status(
      ctx,
      OpenTelemetry.status(:error, format_reason(metadata.reason))
    )

    record_exception(ctx, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  # --- Middleware ---

  def handle_event([:ex_gram, :middleware, :start], _measurements, metadata, config) do
    attach_parent()

    attributes = %{
      "ex_gram.bot" => metadata.bot,
      "ex_gram.middleware" => inspect(metadata.middleware)
    }

    OpentelemetryTelemetry.start_telemetry_span(
      config.tracer_id,
      "#{config.span_prefix}.middleware",
      metadata,
      %{attributes: attributes, kind: :internal}
    )
  end

  def handle_event([:ex_gram, :middleware, :stop], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    if metadata[:halted] do
      OpenTelemetry.Span.set_attribute(ctx, "ex_gram.halted", true)
    end

    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  def handle_event([:ex_gram, :middleware, :exception], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    OpenTelemetry.Span.set_status(
      ctx,
      OpenTelemetry.status(:error, format_reason(metadata.reason))
    )

    record_exception(ctx, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  # --- Polling ---

  def handle_event([:ex_gram, :polling, :start], _measurements, metadata, config) do
    attach_parent()

    attributes = %{"ex_gram.bot" => metadata.bot}

    OpentelemetryTelemetry.start_telemetry_span(
      config.tracer_id,
      "#{config.span_prefix}.polling",
      metadata,
      %{attributes: attributes, kind: :internal}
    )
  end

  def handle_event([:ex_gram, :polling, :stop], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    if updates_count = metadata[:updates_count] do
      OpenTelemetry.Span.set_attribute(ctx, "ex_gram.updates_count", updates_count)
    end

    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  def handle_event([:ex_gram, :polling, :exception], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    OpenTelemetry.Span.set_status(
      ctx,
      OpenTelemetry.status(:error, format_reason(metadata.reason))
    )

    record_exception(ctx, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  # --- Request ---

  def handle_event([:ex_gram, :request, :start], _measurements, metadata, config) do
    attach_parent()

    attributes =
      maybe_put(
        %{
          "ex_gram.method" => metadata.method,
          "ex_gram.request_type" => to_string(metadata.request_type)
        },
        "ex_gram.bot",
        metadata[:bot]
      )

    OpentelemetryTelemetry.start_telemetry_span(
      config.tracer_id,
      "#{config.span_prefix}.request",
      metadata,
      %{attributes: attributes, kind: :client}
    )
  end

  def handle_event([:ex_gram, :request, :stop], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    case metadata[:result] do
      {:error, %ExGram.Error{message: message}} ->
        OpenTelemetry.Span.set_status(ctx, OpenTelemetry.status(:error, message))

      _ ->
        :ok
    end

    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  def handle_event([:ex_gram, :request, :exception], _measurements, metadata, config) do
    ctx = OpentelemetryTelemetry.set_current_telemetry_span(config.tracer_id, metadata)

    OpenTelemetry.Span.set_status(
      ctx,
      OpenTelemetry.status(:error, format_reason(metadata.reason))
    )

    record_exception(ctx, metadata)
    OpentelemetryTelemetry.end_telemetry_span(config.tracer_id, metadata)
  end

  # --- Catch-all (ignored events, e.g. when an option disables them) ---
  def handle_event(_event, _measurements, _metadata, _config), do: :ok

  # --- Private helpers ---

  defp build_config(opts) do
    %{
      span_prefix: Keyword.get(opts, :span_prefix, "ExGram"),
      tracer_id: Keyword.get(opts, :tracer_id, @tracer_id),
      trace_polling: Keyword.get(opts, :trace_polling, true),
      trace_middlewares: Keyword.get(opts, :trace_middlewares, true),
      trace_requests: Keyword.get(opts, :trace_requests, true)
    }
  end

  defp build_event_list(config) do
    base = [
      [:ex_gram, :update, :start],
      [:ex_gram, :update, :stop],
      [:ex_gram, :update, :exception],
      [:ex_gram, :handler, :start],
      [:ex_gram, :handler, :stop],
      [:ex_gram, :handler, :exception]
    ]

    polling =
      if config.trace_polling do
        [
          [:ex_gram, :polling, :start],
          [:ex_gram, :polling, :stop],
          [:ex_gram, :polling, :exception]
        ]
      else
        []
      end

    middlewares =
      if config.trace_middlewares do
        [
          [:ex_gram, :middleware, :start],
          [:ex_gram, :middleware, :stop],
          [:ex_gram, :middleware, :exception]
        ]
      else
        []
      end

    requests =
      if config.trace_requests do
        [
          [:ex_gram, :request, :start],
          [:ex_gram, :request, :stop],
          [:ex_gram, :request, :exception]
        ]
      else
        []
      end

    base ++ polling ++ middlewares ++ requests
  end

  defp attach_parent do
    parent_context =
      case OpentelemetryProcessPropagator.fetch_ctx(self()) do
        :undefined ->
          OpentelemetryProcessPropagator.fetch_parent_ctx(1, :"$callers")

        ctx ->
          ctx
      end

    if parent_context == :undefined do
      :undefined
    else
      OpenTelemetry.Ctx.attach(parent_context)
    end
  end

  # defp dettach_parent(:undefined), do: :ok
  # defp dettach_parent(parent_token), do: OpenTelemetry.Ctx.detach(parent_token)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp format_reason(reason) when is_exception(reason), do: Exception.message(reason)
  defp format_reason(reason), do: inspect(reason)

  defp record_exception(ctx, %{reason: reason, stacktrace: stacktrace})
       when is_exception(reason) do
    OpenTelemetry.Span.record_exception(ctx, reason, stacktrace, [])
  end

  defp record_exception(_ctx, _metadata), do: :ok
end
