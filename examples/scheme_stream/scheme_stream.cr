require "../../src/positron"

# Streaming scheme-response demo: `app://scheme-stream/live` answers
# with a `SchemeResponse.streaming` body — a text ticker whose chunks
# the frontend reads through `fetch().body.getReader()`. The transport
# is the custom URI scheme itself (no server, no port): WebKit feeds
# WKURLSchemeTask/didReceiveData: per chunk, WebKitGTK drains a pipe
# through a GInputStream, Android pulls a Java InputStream over the
# shim's queue — all with backpressure (the next chunk is produced
# only after the WebView consumed the previous one). The Stop button
# aborts the fetch: the host observes the cancellation through
# `source.cancelled?` and the producer stops.
#
# NOTE Windows: WebView2 requires the response stream to be complete
# when the WebResourceRequested deferral completes, so the body is
# buffered there and delivered at once at the end (see
# adapters/windows/webview2.cr) — the demo still works, the reader
# just receives everything at completion.
class SchemeStreamDemoApp < Positron::Application
  # The frontend tree, "/"-rooted. `embed_directory` paths resolve
  # from the compiler's working directory (the repo root, like
  # `rake build:examples` and CI run it).
  embed_directory "examples/scheme_stream/frontend"
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  # How many lines the stream produces before EOF (finite on purpose:
  # an endless stream would never complete on Windows).
  LINES     = 1000
  TICK_RATE = 50.milliseconds

  def register_commands(registry : Positron::CommandRegistry)
    # Frontend progress reports (the reader loop calls this): the
    # bridge + streaming demo in one — the backend console carries
    # the stream stats.
    registry.register("demo.report") do |request|
      STDERR.puts "[scheme_stream] #{request.args}"
      Positron::CommandResult.new(
        success: true,
        data: JSON.parse("{}")
      )
    end
  end

  def on_ready
    webview.register_uri_scheme("app") do |path|
      serve_app_file(path)
    end

    webview.create(Positron::WebViewConfig.new(
      title: "Positron — scheme streaming demo",
      width: 860,
      height: 620,
      close_to_tray: false,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") { |json| host.dispatch(json) }
    webview.load_url("app://scheme-stream/application.html")
  end

  # --- embedded frontend serving (app:// scheme) ---

  private def serve_app_file(path : String) : Positron::SchemeResponse?
    return serve_live if path == "/live" || path.starts_with?("/live?")
    # Query strings reach some scheme handlers as part of the path —
    # strip before the embedded-tree lookup.
    path = path.split('?').first
    path = "/application.html" if path.blank? || path == "/"
    bytes = embedded_file?(path) || return nil

    # HTML gets the Positron JS runtime + state hydration injected —
    # the same substitution the camera example performs.
    if path.ends_with?(".html")
      html = String.new(bytes)
        .sub("{{RUNTIME_JS}}", app_runtime_js)
        .sub("{{HYDRATE_JS}}", app_hydrate_js)
        .sub("{{ICON_HTML}}", embedded_icon_html)
      return Positron::SchemeResponse.new(html.to_slice, "text/html; charset=utf-8")
    end

    Positron::SchemeResponse.new(bytes, mime_for(path))
  end

  # The streaming endpoint: each `next_chunk` call produces one line,
  # paced by a sleep INSIDE the producer (allowed — it runs on a
  # background fiber, never the GUI thread) and observed through
  # `source.cancelled?` (aborting the fetch reader loop → the adapter
  # cancels the source → the producer exits early).
  private def serve_live : Positron::SchemeResponse?
    line = 0
    Positron::SchemeResponse.streaming("text/plain; charset=utf-8") do
      sleep TICK_RATE
      line += 1
      next nil if line > LINES
      "chunk ##{line} — #{Time.local.to_s("%H:%M:%S.%6L")} — поток из Crystal через scheme-handler\n".to_slice
    end
  end

  private def app_runtime_js : String
    facade = Positron::JSFacadeGenerator.new(plugins.to_a)
    facade.runtime_js
  end

  private def app_hydrate_js : String
    facade = Positron::JSFacadeGenerator.new(plugins.to_a)
    snapshot = host.try(&.state_manager.snapshot)
    return facade.hydrate_js(JSON.parse("{}").as_h) unless snapshot
    facade.hydrate_js(snapshot)
  end

  private def mime_for(path : String) : String
    case File.extname(path)
    when ".html" then "text/html; charset=utf-8"
    when ".css"  then "text/css; charset=utf-8"
    when ".js"   then "application/javascript; charset=utf-8"
    when ".svg"  then "image/svg+xml"
    when ".png"  then "image/png"
    else              "application/octet-stream"
    end
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(SchemeStreamDemoApp)
{% else %}
  SchemeStreamDemoApp.new.run
{% end %}
