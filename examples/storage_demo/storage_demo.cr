require "../../src/positron"

class StorageDemoApp < Positron::Application
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  def configure_plugins
    use Positron::Plugins::StoragePlugin
  end

  def register_commands(registry)
    command_registry
  end

  def on_ready
    webview.create(Positron::WebViewConfig.new(
      title: "Positron Storage Demo",
      width: 680,
      height: 560,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") do |json|
      host.dispatch(json)
    end

    webview.load_html(application_html)
  end

  @[Positron::Command]
  def demo_root : String
    # Desktop: a scratch dir under the user cache (writable, real
    # path — the plain-path half of the handle model). Android: the
    # tree picker is the way in, see pickFolder().
    dir = File.join(Sysports::UserDirs.cache, "positron_storage_demo")
    Dir.mkdir_p(dir)
    dir
  end

  @[Positron::Command]
  def seed_demo_files : String
    dir = demo_root
    Dir.mkdir_p(File.join(dir, "notes"))
    File.write(File.join(dir, "notes", "readme.md"), "Storage demo scratch dir.")
    File.write(File.join(dir, "todo.txt"), "try pick_folder on Android")
    dir
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(StorageDemoApp)
{% else %}
  StorageDemoApp.new.run
{% end %}
