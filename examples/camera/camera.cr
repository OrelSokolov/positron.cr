require "../../src/positron"

# Camera demo — live preview through the OS WebView.
#
# The frontend is served over the custom `app://` scheme from a tree
# embedded at compile time (`embed_directory` + WebViewPort#
# register_uri_scheme). That matters for media APIs: a custom scheme is
# a secure context, while pages loaded with `load_html` have an opaque
# origin and expose no `navigator.mediaDevices` at all.
#
# Capture comes in two flavours, picked at runtime:
#   - web (`getUserMedia` / `enumerateDevices` / `applyConstraints`) —
#     the host's part is granting the WebView's permission requests
#     (see the WebKitGTK `permission-request` handler in the Linux
#     adapter; every grant is broadcast as `permission.requested` and
#     logged live below);
#   - native (the camera plugin, real on iOS, Android and macOS) — the
#     host captures in-process (AVFoundation on iOS/macOS, camera2 NDK
#     on Android) and the frontend streams frames from this `app://`
#     scheme (`/native-stream`, one chunk per frame: 12-byte header +
#     RGBA, read with fetch().body.getReader(); `/native-frame` is the
#     single-frame pull variant). WKWebView runs
#     getUserMedia in XPC processes the app cannot reach, so on iOS
#     this is the only working path; on Android it is parity for apps
#     that want frames host-side (the WebView's own getUserMedia works
#     too — picked at runtime). On macOS getUserMedia in the WebView
#     works (WKUIDelegate grant + bundled TCC identity), but the frames
#     stay in the XPC processes — the native path is the one that hands
#     pixels to the host; run it bundled (`rake build:camera_app`,
#     NSCameraUsageDescription — a bare binary is killed by TCC's
#     privacy-violation abort, not just left unprompted).
class CameraDemoApp < Positron::Application
  # The frontend tree, "/"-rooted. `embed_directory` paths resolve from
  # the compiler's working directory (the repo root, like `rake
  # build:examples` and CI run it).
  embed_directory "examples/camera/frontend"
  # Icon accessors (icon_source etc.) for the window and tray.
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  def configure_plugins
    use Positron::Plugins::Camera
  end

  def on_ready
    webview.register_uri_scheme("app") do |path|
      serve_app_file(path)
    end

    webview.create(Positron::WebViewConfig.new(
      title: "Positron Camera Demo",
      width: 960,
      height: 640,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") do |json|
      host.dispatch(json)
    end

    webview.load_url("app://camera/application.html")
  end

  # --- embedded frontend serving (app:// scheme) ---

  private def serve_app_file(path : String) : Positron::SchemeResponse?
    return serve_native_stream if path == "/native-stream" || path.starts_with?("/native-stream?")
    return serve_native_frame if path == "/native-frame" || path.starts_with?("/native-frame?")
    path = "/index.html" if path.blank? || path == "/"
    bytes = embedded_file?(path) || return nil

    # HTML gets the Positron JS runtime + state hydration injected —
    # the same substitution the dev asset server performs for served
    # pages, so Positron.on(...) works in embedded mode too.
    if path.ends_with?(".html")
      html = String.new(bytes)
        .sub("{{RUNTIME_JS}}", app_runtime_js)
        .sub("{{HYDRATE_JS}}", app_hydrate_js)
        .sub("{{ICON_HTML}}", embedded_icon_html)
      return Positron::SchemeResponse.new(html.to_slice, "text/html; charset=utf-8")
    end

    Positron::SchemeResponse.new(bytes, mime_for(path))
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

  # Latest native-capture frame: 12-byte header (magic "PRFA" +
  # u32 LE width/height) + RGBA bytes. Empty body = no frame yet (the
  # frontend keeps polling).
  private def serve_native_frame : Positron::SchemeResponse?
    camera = plugins["camera"]?.as?(Positron::Plugins::Camera)
    return Positron::SchemeResponse.new(Bytes.empty, "application/octet-stream") unless camera

    if frame = camera.adapter.latest_frame
      header = Positron::Plugins::Camera.frame_header(frame[:width], frame[:height])
      bytes = Bytes.new(header.size + frame[:bytes].size)
      header.copy_to(bytes)
      frame[:bytes].copy_to(bytes + header.size)
      Positron::SchemeResponse.new(bytes, "application/octet-stream")
    else
      Positron::SchemeResponse.new(Bytes.empty, "application/octet-stream")
    end
  end

  # Continuous frame stream — the frontend's live-preview transport.
  # Each chunk is one camera frame in the `/native-frame` layout
  # (12-byte header + RGBA), read with `fetch().body.getReader()`.
  # Two things make this the right shape for a 30 fps video feed
  # (per-frame `fetch("/native-frame")` polling caps around 20 fps:
  # one HTTP-ish roundtrip + setTimeout per frame):
  #   - no per-frame request: one long-lived response, chunks are
  #     pushed as produced (backpressured — the producer wakes only
  #     after the WebView consumed the previous chunk);
  #   - `next_chunk` runs on a background fiber, so the BGRA→RGBA
  #     conversion never blocks the GUI run loop.
  # The producer paces to the camera (it waits for a FRESH frame —
  # duplicates are skipped) and ends the body with EOF when capture
  # stops (`camera.stop` → `adapter.running?` false → nil chunk).
  private def serve_native_stream : Positron::SchemeResponse?
    camera = plugins["camera"]?.as?(Positron::Plugins::Camera)
    return nil unless camera

    adapter = camera.adapter
    # Chunk buffer reused across frames (captured by the closure): the
    # platform adapters copy every chunk before pulling the next one
    # (NSData on WebKit, memcpy into the Android stream queue), so a
    # reused buffer is safe and keeps a 30 fps feed allocation-free —
    # GC pauses drop frames otherwise.
    buf = Bytes.empty
    # Stall detection: armed after the first delivered frame. When the
    # camera stops delivering while the adapter still reports running
    # (device taken over by another process, unplugged, session
    # error), frames simply stop — without this deadline the body
    # never ends, the reader never sees EOF and the frontend keeps the
    # last frame on screen forever (a frozen "stop frame").
    delivered = false
    Positron::SchemeResponse.streaming("application/octet-stream") do
      frame = nil
      deadline = nil
      while adapter.running?
        frame = adapter.latest_frame
        break if frame
        if delivered
          deadline ||= Time.monotonic + 2.seconds
          break if Time.monotonic > deadline
        end
        # Wait for a fresh frame; the sleep parks this fiber only.
        sleep 5.milliseconds
      end
      next nil unless frame
      delivered = true

      need = 12 + frame[:bytes].size
      buf = Bytes.new(need) if buf.size != need
      Positron::Plugins::Camera.frame_header(frame[:width], frame[:height]).copy_to(buf)
      frame[:bytes].copy_to(buf + 12)
      buf
    end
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
  Positron::EntryAndroid.app(CameraDemoApp)
{% else %}
  CameraDemoApp.new.run
{% end %}
