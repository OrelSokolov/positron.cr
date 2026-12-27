require "../../src/positron"

class SystemIntegrationApp < Positron::Application
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  def configure_plugins
    # The sysports parity surface: shell (open URL / reveal / open
    # path), wake lock, network state, app-icon badge, haptics, share
    # sheet — plus theme (reduced_motion) and fs (user_dir) extensions.
    use Positron::Plugins::Shell
    use Positron::Plugins::WakeLock
    use Positron::Plugins::Network
    use Positron::Plugins::Badge
    use Positron::Plugins::Haptics
    use Positron::Plugins::Share
    use Positron::Plugins::Theme
    use Positron::Plugins::Filesystem
    use Positron::Plugins::Clipboard
  end

  def register_commands(registry)
    command_registry
  end

  def on_ready
    webview.create(Positron::WebViewConfig.new(
      title: "Positron System Integration",
      width: 720,
      height: 560,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") do |json|
      host.dispatch(json)
    end

    webview.load_html(application_html)
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(SystemIntegrationApp)
{% else %}
  SystemIntegrationApp.new.run
{% end %}
