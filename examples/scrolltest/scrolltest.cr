require "json"
require "random"
require "../../src/positron"

# ScrollTest: a big table (5000 rows) served by the Crystal host and
# rendered in the WebView — checks scroll performance through the
# platform WebView (desktop, Android, iOS).
class ScrollTestApp < Positron::Application
  # Embed frontend/application.html, application.css, application.js and icon.
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  ROWS = 5000

  def configure_plugins
    use Positron::Plugins::Logger
  end

  def register_commands(registry)
    command_registry
  end

  def on_ready
    webview.create(Positron::WebViewConfig.new(
      title: "ScrollTest",
      width: 900,
      height: 640,
      icon: icon_source(:svg),
      close_to_tray: false
    ))

    webview.bind("crystal") do |json|
      STDOUT.puts "[Crystal Host] received from JS: #{json[0, 120]}"
      STDOUT.flush
      host.dispatch(json)
    end

    webview.load_html(application_html)
  end

  # The whole dataset is owned by the host; the frontend only renders it.
  @[Positron::Command]
  def rows : Array(Hash(String, JSON::Any))
    rng = Random.new(42)
    categories = ["networking", "compiler", "database", "runtime", "scheduler"]
    statuses = ["active", "idle", "pending", "error"]

    Array.new(ROWS) do |i|
      {
        "id"       => JSON.parse((i + 1).to_json),
        "name"     => JSON.parse("job-#{rng.rand(900_000) + 100_000}".to_json),
        "category" => JSON.parse(categories[rng.rand(categories.size)].to_json),
        "value"    => JSON.parse((rng.rand(100_000) / 100.0).round(2).to_json),
        "status"   => JSON.parse(statuses[rng.rand(statuses.size)].to_json),
        "updated"  => JSON.parse(("2026-12-%02d %02d:%02d" % [rng.rand(9) + 1, rng.rand(24), rng.rand(60)]).to_json),
      }
    end
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(ScrollTestApp)
{% else %}
  ScrollTestApp.new.run
{% end %}

