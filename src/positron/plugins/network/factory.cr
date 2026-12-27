require "./adapter"

# Platform adapter sources are gated by target flags so their @[Link]
# annotations never reach foreign builds.
{% if flag?(:android) %}
  require "./android"
{% elsif flag?(:ios) %}
  # iOS: no bridge wired (the same honest gap egui.cr reports) — the
  # base adapter's Unknown default answers.
{% elsif flag?(:darwin) %}
  require "./macos"
{% else %}
  # Linux / Windows: the sysports shard owns the walk.
  require "./desktop"
{% end %}

module Positron::Plugins
  # iOS: no bridge wired (the same honest gap egui.cr reports).
  class IOsNetworkAdapter < NetworkAdapter
    def state : NetworkState
      NetworkState::Unknown
    end
  end

  # Compile-time factory that picks the network adapter for the
  # current target platform.
  module NetworkAdapterFactory
    def self.create : NetworkAdapter
      {% if flag?(:android) %}
        AndroidNetworkAdapter.new
      {% elsif flag?(:ios) %}
        # NWPathMonitor bridge is future work — Unknown, like egui.
        IOsNetworkAdapter.new
      {% elsif flag?(:darwin) %}
        MacOSNetworkAdapter.new
      {% else %}
        DesktopNetworkAdapter.new
      {% end %}
    end
  end
end
