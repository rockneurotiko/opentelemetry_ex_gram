defmodule OpentelemetryExGramTest do
  @moduledoc """
  Integration tests for OpentelemetryExGram span generation and context propagation.

  Uses opentelemetry_test_processor to receive and assert on OTel spans.
  All bots use handler_mode: :sync (default from ExGram.Test.start_bot/3) so spans
  complete before assertions.
  """
  use ExUnit.Case, async: true
  use ExGram.Test

  alias OpenTelemetryTestProcessor, as: OtelTest
  alias OpenTelemetryTestProcessor.Span

  require Span

  setup {OtelTest, :set_from_context}

  # ---------------------------------------------------------------------------
  # Test bot modules
  # ---------------------------------------------------------------------------

  defmodule BasicBot do
    @moduledoc false
    use ExGram.Bot, name: :otel_basic_bot

    command("start")
    command("crash")

    middleware(ExGram.Middleware.IgnoreUsername)

    def handle({:command, :start, _}, context) do
      answer(context, "Hello!")
    end

    def handle({:command, :crash, _}, _context) do
      raise "intentional crash for testing"
    end

    def handle(_, context), do: context
  end

  setup context do
    OtelTest.start()
    {bot_name, _} = ExGram.Test.start_bot(context, BasicBot)
    OpentelemetryExGram.Test.setup(bot_name)
    {:ok, bot_name: bot_name}
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp build_user(attrs \\ %{}) do
    defaults = %{
      id: System.unique_integer([:positive]),
      is_bot: false,
      first_name: "Test"
    }

    struct(ExGram.Model.User, Map.merge(defaults, attrs))
  end

  defp build_chat(attrs \\ %{}) do
    defaults = %{
      id: System.unique_integer([:positive]),
      type: "private"
    }

    struct(ExGram.Model.Chat, Map.merge(defaults, attrs))
  end

  defp build_message(attrs) do
    defaults = %{
      message_id: System.unique_integer([:positive]),
      date: System.system_time(:second),
      chat: build_chat(),
      from: build_user()
    }

    struct(ExGram.Model.Message, Map.merge(defaults, attrs))
  end

  defp build_update(attrs) do
    defaults = %{
      update_id: System.unique_integer([:positive])
    }

    struct(ExGram.Model.Update, Map.merge(defaults, attrs))
  end

  defp build_text_update(text) do
    build_update(%{
      message:
        build_message(%{
          chat: build_chat(%{id: 123}),
          text: text
        })
    })
  end

  # ---------------------------------------------------------------------------
  # Update span
  # ---------------------------------------------------------------------------

  describe "[:ex_gram, :update] span" do
    test "creates an ExGram.update span on update processing", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      update_name = "#{bot_name}.update"

      assert_receive {:trace_span, %Span{name: ^update_name} = span}, 1000
      assert span.attributes["ex_gram.bot"] == bot_name
      assert span.attributes["ex_gram.update_id"]
    end

    test "span status is unset on success", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      update_name = "#{bot_name}.update"

      assert_receive {:trace_span, %Span{name: ^update_name, status: status}}, 1000
      assert status.status in [:ok, :unset]
    end
  end

  # ---------------------------------------------------------------------------
  # Handler span
  # ---------------------------------------------------------------------------

  describe "[:ex_gram, :handler] span" do
    test "creates an ExGram.handler span on handler execution", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      handler_name = "#{bot_name}.handler"

      assert_receive {:trace_span, %Span{name: ^handler_name} = span}, 1000
      assert span.attributes["ex_gram.handler"]
      assert span.attributes["ex_gram.bot"] == bot_name
    end

    test "handler span is a child of the update span", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      update_name = "#{bot_name}.update"
      handler_name = "#{bot_name}.handler"

      assert_receive {:trace_span,
                      %Span{
                        name: ^update_name,
                        attributes: %{"ex_gram.bot" => ^bot_name},
                        original_span: update_span
                      }},
                     1000

      assert_receive {:trace_span,
                      %Span{
                        name: ^handler_name,
                        attributes: %{"ex_gram.bot" => ^bot_name},
                        original_span: handler_span
                      }},
                     1000

      update_trace_id = Span.span(update_span, :trace_id)
      handler_trace_id = Span.span(handler_span, :trace_id)
      assert handler_trace_id == update_trace_id

      # Handler parent span_id must be the update span_id
      handler_parent_id = Span.span(handler_span, :parent_span_id)
      update_span_id = Span.span(update_span, :span_id)
      assert handler_parent_id == update_span_id
    end
  end

  # ---------------------------------------------------------------------------
  # Handler exception
  # ---------------------------------------------------------------------------

  describe "handler exception" do
    test "sets error status on handler exception", %{bot_name: bot_name} do
      ExUnit.CaptureLog.capture_log(fn ->
        catch_exit(ExGram.Test.push_update(bot_name, build_text_update("/crash")))
      end)

      handler_name = "#{bot_name}.handler"

      assert_receive {:trace_span, %Span{name: ^handler_name, status: status}}, 1000
      assert status.status == :error
    end
  end

  # ---------------------------------------------------------------------------
  # Middleware spans
  # ---------------------------------------------------------------------------

  describe "[:ex_gram, :middleware] span" do
    test "creates an ExGram.middleware span per middleware", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      middleware_name = "#{bot_name}.middleware"

      assert_receive {:trace_span, %Span{name: ^middleware_name} = span}, 1000
      assert span.attributes["ex_gram.middleware"] =~ "IgnoreUsername"
    end

    test "middleware spans are disabled with trace_middlewares: false", %{bot_name: bot_name} do
      OpentelemetryExGram.Test.setup("DisableTraceMiddleware", trace_middlewares: false)

      ExGram.Test.push_update(bot_name, build_text_update("hello"))

      assert_receive {:trace_span, %Span{name: "DisableTraceMiddleware.update"}}, 1000
      assert_receive {:trace_span, %Span{name: "DisableTraceMiddleware.handler"}}, 1000
      refute_receive {:trace_span, %Span{name: "DisableTraceMiddleware.middleware"}}, 200
    end
  end

  # ---------------------------------------------------------------------------
  # Request spans
  # ---------------------------------------------------------------------------

  describe "[:ex_gram, :request] span" do
    test "creates an ExGram.request span on API call", %{bot_name: bot_name} do
      ExGram.Test.expect(:send_message, fn _body ->
        {:ok, %{message_id: 1, chat: %{id: 123, type: "private"}, date: 0, text: "Hello!"}}
      end)

      ExGram.Test.push_update(bot_name, build_text_update("/start"))

      request_name = "#{bot_name}.request"

      assert_receive {:trace_span, %Span{name: ^request_name} = span}, 1000
      assert span.attributes["ex_gram.method"] == "sendMessage"
      assert span.attributes["ex_gram.request_type"] == "post"
    end

    test "request span status is error on API error result", %{bot_name: bot_name} do
      ExGram.Test.expect(:send_message, fn _body ->
        {:error, %ExGram.Error{code: 403, message: "Forbidden: bot was blocked by the user"}}
      end)

      ExGram.Test.push_update(bot_name, build_text_update("/start"))

      request_name = "#{bot_name}.request"

      assert_receive {:trace_span, %Span{name: ^request_name, status: status}}, 1000
      assert status.status == :error
      assert status.message =~ "Forbidden"
    end

    test "request spans are disabled with trace_requests: false", %{bot_name: bot_name} do
      OpentelemetryExGram.Test.setup("TraceRequestsDisabled", trace_requests: false)

      ExGram.Test.expect(:send_message, fn _body ->
        {:ok, %{message_id: 1, chat: %{id: 123, type: "private"}, date: 0, text: "Hello!"}}
      end)

      ExGram.Test.push_update(bot_name, build_text_update("/start"))

      assert_receive {:trace_span, %Span{name: "TraceRequestsDisabled.update"}}, 1000
      refute_receive {:trace_span, %Span{name: "TraceRequestsDisabled.request"}}, 200
    end
  end

  # ---------------------------------------------------------------------------
  # Custom span prefix
  # ---------------------------------------------------------------------------

  describe "Custom span prefix" do
    test "span prefix option is respected", %{bot_name: bot_name} do
      ExGram.Test.expect(:send_message, fn _body ->
        {:ok, %{message_id: 1, chat: %{id: 123, type: "private"}, date: 0, text: "Hello!"}}
      end)

      OpentelemetryExGram.Test.setup("CustomSpanPrefixTest")

      ExGram.Test.push_update(bot_name, build_text_update("/start"))

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.update"} = span}, 1000
      assert span.attributes["ex_gram.bot"] == bot_name

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.handler"} = span}, 1000
      assert span.attributes["ex_gram.handler"]
      assert span.attributes["ex_gram.bot"] == bot_name

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.middleware"} = span}, 1000
      assert span.attributes["ex_gram.middleware"] =~ "IgnoreUsername"

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.request"} = span}, 1000
      assert span.attributes["ex_gram.method"] == "sendMessage"
      assert span.attributes["ex_gram.request_type"] == "post"

      # Exceptions
      ExUnit.CaptureLog.capture_log(fn ->
        catch_exit(ExGram.Test.push_update(bot_name, build_text_update("/crash")))
      end)

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.handler", status: status}},
                     1000

      assert status.status == :error

      ExGram.Test.expect(:send_message, fn _body ->
        {:error, %ExGram.Error{code: 403, message: "Forbidden: bot was blocked by the user"}}
      end)

      ExGram.Test.push_update(bot_name, build_text_update("/start"))

      assert_receive {:trace_span, %Span{name: "CustomSpanPrefixTest.request", status: status}},
                     1000

      assert status.status == :error
      assert status.message =~ "Forbidden"
    end
  end

  # ---------------------------------------------------------------------------
  # Context propagation (async mode)
  # ---------------------------------------------------------------------------

  describe "context propagation in async handler_mode" do
    setup context do
      OtelTest.start()
      {bot_name, _} = ExGram.Test.start_bot(context, BasicBot, handler_mode: :async)
      OpentelemetryExGram.Test.setup(bot_name)

      test_pid = self()
      async_name = "#{bot_name}.async_test"

      :telemetry.attach(
        async_name,
        [:ex_gram, :handler, :start],
        &__MODULE__.allow_otel_handler/4,
        %{
          test_pid: test_pid
        }
      )

      on_exit(fn ->
        :telemetry.detach(async_name)
      end)

      {:ok, bot_name: bot_name}
    end

    def allow_otel_handler(_event, _, _, %{test_pid: test_pid}) do
      OtelTest.allow(test_pid, self())
    end

    test "handler span is linked to update span even across spawn boundary", %{bot_name: bot_name} do
      ExGram.Test.push_update(bot_name, build_text_update("hello"))
      handler_name = "#{bot_name}.handler"
      update_name = "#{bot_name}.update"

      # Allow enough time for async handler to complete
      assert_receive {:trace_span, %Span{name: ^handler_name, original_span: handler_span}}, 2000
      assert_receive {:trace_span, %Span{name: ^update_name, original_span: update_span}}, 2000

      # Both spans share the same trace ID - context propagated across spawn
      handler_trace_id = Span.span(handler_span, :trace_id)
      update_trace_id = Span.span(update_span, :trace_id)
      assert handler_trace_id == update_trace_id
    end
  end
end
