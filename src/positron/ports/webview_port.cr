module Positron
  # A response to a custom URI scheme request (see WebViewPort#register_uri_scheme):
  # raw body bytes plus the MIME type to serve them with.
  struct SchemeResponse
    getter bytes : Bytes
    getter mime_type : String
    # Set for streaming responses (`.streaming`): the adapter pulls
    # chunks from it lazily and relays backpressure — see SchemeSource.
    getter source : SchemeSource?

    def initialize(@bytes : Bytes, @mime_type : String, @source : SchemeSource? = nil)
    end

    # A streaming response: the body is produced lazily by pulling
    # `next_chunk` (blocking is allowed — it runs on a background
    # fiber, never the GUI thread). Return `nil` for end of body.
    #
    # On the frontend this is a fetch with a ReadableStream body:
    #
    #     const res = await fetch("app://demo/live");
    #     const reader = res.body.getReader();
    #     while (true) { const {done, value} = await reader.read(); ... }
    #
    # Chunks are relayed with backpressure — the next chunk is pulled
    # only after the previous one was consumed by the WebView — and
    # the source stops when the consumer aborts the fetch (navigates
    # away, stream cancelled): the producer observes `SchemeSource#cancelled?`
    # between chunks; a currently blocked `next_chunk` proc may stay
    # parked after cancellation (a parked fiber, not a hung thread).
    def self.streaming(mime_type : String, &next_chunk : -> Bytes?) : SchemeResponse
      new(Bytes.empty, mime_type, SchemeSource.new(&next_chunk))
    end

    def streaming? : Bool
      !@source.nil?
    end
  end

  # Lazy chunk source behind `SchemeResponse.streaming` — the port-level
  # contract every platform adapter implements (WKURLSchemeTask
  # didReceiveData: on WebKit, a GInputStream the network process drains
  # on WebKitGTK, a Java InputStream on Android; Windows buffers to
  # completion inside a deferral — the WebView2 API requires the full
  # stream by the time the deferral completes).
  #
  # `next_chunk` may block (channel receive, sleep, IO wait): adapters
  # pull it on a background fiber. Thread-safety: one puller at a time;
  # `#cancel` may be called from the GUI thread (simple Bool flag).
  class SchemeSource
    def initialize(&@next_chunk : -> Bytes?)
      @cancelled = false
    end

    # Next chunk of body bytes, or nil at end of body / after cancel.
    def next_chunk : Bytes?
      return nil if @cancelled
      @next_chunk.call
    end

    # Consumer-side stop (fetch aborted, navigation cancelled the
    # task). Idempotent; later #next_chunk calls return nil.
    def cancel : Nil
      @cancelled = true
    end

    def cancelled? : Bool
      @cancelled
    end
  end

  # Abstract UI surface exposed to the Crystal Host.
  #
  # The frontend runtime communicates with the host through a generic
  # `PositronBridge.postMessage` object that each adapter injects. The host
  # sends data back via `eval_js` (e.g. calling `window.__positronResolve`).
  abstract class WebViewPort
    abstract def create(config : WebViewConfig)
    abstract def load_url(url : String)
    abstract def load_html(html : String, base_url : String? = nil)
    abstract def eval_js(script : String)
    abstract def show
    abstract def hide
    abstract def close

    # Bind a JS message channel.
    #
    # The adapter must:
    #   1. Inject a platform shim that defines `window.PositronBridge.postMessage`
    #      and forwards JS messages to the given handler.
    #   2. Call `handler` with the JSON string received from JS.
    #   3. If the handler returns a non-empty string, evaluate it as JS.
    abstract def bind(name : String, &handler : String -> String)

    # Close-veto hook (Wails `OnBeforeClose` analogue). Called on the GUI
    # thread when the *user* requests window close (close button / WM
    # close / windowShouldClose). Return false from the callback to keep
    # the window open. Programmatic `Host#stop` never consults it.
    #
    # Wired automatically by `DesktopHost` to `Application#on_before_close`.
    property before_close : (-> Bool)?

    # Whether the user-initiated close may proceed: true when no
    # before_close callback is set (default allow), otherwise whatever
    # the callback returns.
    def allow_close? : Bool
      callback = before_close
      callback ? callback.call : true
    end

    # Serve a custom URI scheme (e.g. `app://`) from the host process, so
    # embedded assets can be loaded without any HTTP server. The handler
    # receives the request path ("/index.html") and returns a SchemeResponse,
    # or nil for "not found" (served as an empty body).
    #
    # Streaming responses (`SchemeResponse.streaming`) are served
    # incrementally on macOS/iOS/Linux/Android with backpressure (the
    # adapter pulls the next chunk only after the WebView consumed the
    # previous one); on Windows the body is buffered to completion inside
    # a deferral — WebView2's response stream must be complete when the
    # deferral completes, so infinite streams (live MJPEG) do not
    # complete there.
    #
    # Call this BEFORE `create` — on some platforms schemes must be
    # registered before the WebView instantiates. Platform adapters that do
    # not support custom schemes raise.
    def register_uri_scheme(scheme : String, &handler : String -> SchemeResponse?)
      raise "register_uri_scheme is not implemented on this platform"
    end

    # --- Window management ---
    #
    # A WebView port on the desktop is also the window that hosts it.
    # These capabilities are optional: platform adapters that do not
    # support them raise at call time. Window changes are broadcast on the
    # EventBus as `window.*` events (resized, moved, maximized,
    # unmaximized, fullscreened, unfullscreened) and forwarded to the
    # frontend via `Host#emit_to_js`.

    def set_title(title : String) : Nil
      raise "set_title is not implemented on this platform"
    end

    def resize(width : Int32, height : Int32) : Nil
      raise "resize is not implemented on this platform"
    end

    def center : Nil
      raise "center is not implemented on this platform"
    end

    def set_minimum_size(width : Int32, height : Int32) : Nil
      raise "set_minimum_size is not implemented on this platform"
    end

    def set_maximum_size(width : Int32, height : Int32) : Nil
      raise "set_maximum_size is not implemented on this platform"
    end

    def maximize : Nil
      raise "maximize is not implemented on this platform"
    end

    def unmaximize : Nil
      raise "unmaximize is not implemented on this platform"
    end

    def maximized? : Bool
      raise "maximized? is not implemented on this platform"
    end

    def fullscreen : Nil
      raise "fullscreen is not implemented on this platform"
    end

    def unfullscreen : Nil
      raise "unfullscreen is not implemented on this platform"
    end

    def set_always_on_top(enabled : Bool) : Nil
      raise "set_always_on_top is not implemented on this platform"
    end

    # enabled=false makes the window frameless (no title bar / borders).
    def set_decorated(decorated : Bool) : Nil
      raise "set_decorated is not implemented on this platform"
    end

    def focus : Nil
      raise "focus is not implemented on this platform"
    end

    def size : {Int32, Int32}
      raise "size is not implemented on this platform"
    end

    def position : {Int32, Int32}
      raise "position is not implemented on this platform"
    end

    # --- Developer tools ---

    def open_devtools : Nil
      raise "open_devtools is not implemented on this platform"
    end

    def close_devtools : Nil
      raise "close_devtools is not implemented on this platform"
    end
  end
end
