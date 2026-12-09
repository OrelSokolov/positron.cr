require "log"

module Positron
  # Streaming layer over the JS bridge: a push channel with no server,
  # port or socket — the WebSocket/SSE analog for in-app WebUI.
  #
  # A `Stream` is opened host-side (`Host#start_stream`); the producer
  # block runs in a background fiber and pushes JSON-able chunks, each
  # delivered to the frontend as a `stream.chunk` event through
  # `Host#emit_to_js` (the single supported host→UI channel, marshalled
  # to the GUI thread on every platform — desktop, Android shim queue,
  # iOS run loop). The JS facade (`Positron.stream.*` in
  # js_facade_generator.cr) buffers chunks per stream id and replays
  # them on claim, so opening a stream from a route handler and
  # resolving the request with `{stream: id}` has no race: chunks that
  # were produced before the promise resolved are not lost.
  #
  # Wire contract (events, payload shape):
  #   stream.chunk  {"stream": id, "data": <chunk>}
  #   stream.done   {"stream": id} | {"stream": id, "canceled": true}
  #   stream.error  {"stream": id, "error": "message"}
  #
  # Termination: the producer calls `#close` (or simply returns — the
  # hub closes the stream in `ensure`), or `#error(message)` on
  # failure. The consumer stops delivery with `PositronStream.cancel()`
  # in JS, which dispatches the `stream.cancel` command (registered by
  # `Host#initialize`): the stream is flagged cancelled, `#push` becomes
  # a no-op and a `stream.done {canceled: true}` event is emitted.
  # Producers should poll `#cancelled?` between chunks to stop work
  # early; blocking producers can register `#on_cancel` for a wake-up.
  #
  # Throughput notes: each chunk is one `eval_js` on the GUI thread —
  # sub-millisecond on desktop, more than enough for LLM-token-rate
  # streaming. There is no backpressure: if the frontend cannot keep
  # up, chunks queue in the WebView. High-frequency producers should
  # coalesce (batch several chunks into one push). Binary/media-sized
  # streams belong on the virtual HTTP host (pull model) instead, like
  # the camera plugin's `latest_frame`.
  #
  # The hub state (`@streams`) is only touched from Crystal fibers
  # (producer fibers + the dispatch fiber running `stream.cancel`) —
  # cooperative and single-threaded, no locking needed. Do not open
  # streams from `:parallel` command handlers (worker threads).
  class Stream
    getter id : String

    @closed = false
    @cancelled = false
    @cancel_callbacks = [] of ->

    # `host` is deliberately untyped here: this file must compile
    # before `host.cr` (Host requires it) — the ivar type is declared
    # in the host.cr reopening.
    def initialize(@host, @id : String)
    end

    # Push one JSON-able chunk to the frontend. No-op after close,
    # error or cancel — a late producer can never resurrect a stream.
    def push(data) : Nil
      return if @closed
      @host.emit_to_js("stream.chunk", {stream: @id, data: data})
    end

    # Finish the stream normally. Emitted automatically when the
    # producer block returns.
    def close : Nil
      return if @closed
      @closed = true
      @host.emit_to_js("stream.done", {stream: @id})
    end

    # Finish the stream with an error — the JS `onError` callbacks
    # receive the message.
    def error(message : String) : Nil
      return if @closed
      @closed = true
      @host.emit_to_js("stream.error", {stream: @id, error: message})
    end

    # Register a wake-up for cancellations of blocking producers
    # (the poll-based `#cancelled?` does not interrupt IO).
    def on_cancel(&callback : ->) : Nil
      @cancel_callbacks << callback
    end

    # Consumer-side cancellation (triggered by the `stream.cancel`
    # command from JS): stops chunk delivery, runs `#on_cancel`
    # callbacks and emits `stream.done {canceled: true}`.
    def cancel! : Nil
      return if @closed
      @cancelled = true
      @closed = true
      @cancel_callbacks.each do |callback|
        begin
          callback.call
        rescue ex
          ::Log.for("positron.stream").error(exception: ex) { "cancel callback for stream '#{@id}' crashed" }
        end
      end
      @host.emit_to_js("stream.done", {stream: @id, canceled: true})
    end

    def closed? : Bool
      @closed
    end

    def cancelled? : Bool
      @cancelled
    end
  end

  # Owns the open streams of one host. `Host#start_stream` /
  # `Host#stream_hub` are the public entry points. `@host` is untyped
  # here for the same reason as in Stream — typed in the host.cr
  # reopening.
  class StreamHub
    def initialize(@host)
      @streams = {} of String => Stream
    end

    # Open a stream: spawn the producer in a background fiber and
    # return the `Stream` immediately (hand `#id` to the frontend so
    # it can claim the chunk buffer). A crashing producer is reported
    # as a `stream.error` event and logged; a returning producer
    # closes the stream.
    def open(&producer : Stream -> _) : Stream
      stream = Stream.new(@host, Random::Secure.hex(8))
      @streams[stream.id] = stream
      spawn(name: "positron-stream-#{stream.id}") do
        begin
          producer.call(stream)
        rescue ex : Exception
          ::Log.for("positron.stream").error(exception: ex) { "producer for stream '#{stream.id}' crashed" }
          stream.error(ex.message || ex.class.name)
        ensure
          stream.close
          @streams.delete(stream.id)
        end
      end
      stream
    end

    # Cancel by id (the `stream.cancel` command). Returns false for
    # unknown ids — an already-finished stream cannot be cancelled.
    def cancel(id : String) : Bool
      if stream = @streams[id]?
        stream.cancel!
        true
      else
        false
      end
    end
  end
end
