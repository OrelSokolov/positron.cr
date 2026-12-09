require "json"
require "../../src/positron"

# Streaming demo: a route opens a `Positron::Stream` that "generates"
# tokens word-by-word (a stand-in for an LLM response) and pushes each
# chunk to the frontend as it is produced — over the JS bridge, no
# server, port or websocket. The route answers at once with the stream
# id; the JS side claims it via `Positron.stream.post('/demo/start')`,
# which replays buffered chunks, so early chunks are never lost. The
# cancel button dispatches the `stream.cancel` command and the
# generator observes `#cancelled?` mid-flight.
class StreamDemoApp < Positron::Application
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  SENTENCE = "Positron streams chunks from Crystal to the WebView " \
             "over the JS bridge — no server, no port, no websocket, " \
             "and the same bridge works on every platform."

  def configure_plugins
    use Positron::Plugins::Logger
  end

  def draw_routes(router : Positron::Router)
    # Opens the stream and returns immediately with the id — the
    # words arrive later, as stream.chunk events.
    router.post "/demo/start" do |request|
      delay = request.body["delay"]?.try(&.as_i?) || 60

      stream = host.start_stream do |s|
        SENTENCE.split(' ').each do |word|
          break if s.cancelled?
          s.push({text: word + " "})
          sleep delay.milliseconds
        end
      end

      {stream: stream.id}
    end
  end

  def on_ready
    webview.create(Positron::WebViewConfig.new(
      title: "Positron — streaming demo",
      width: 720,
      height: 520,
      close_to_tray: false,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") { |json| host.dispatch(json) }
    webview.load_html(application_html)
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(StreamDemoApp)
{% else %}
  StreamDemoApp.new.run
{% end %}
