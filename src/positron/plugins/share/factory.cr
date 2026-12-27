require "./adapter"

# Platform adapter sources are gated by target flags.
{% if flag?(:android) %}
  require "./android"
{% elsif flag?(:ios) %}
  require "./ios"
{% else %}
  # Desktops: no share sheet — clipboard fallback (wired by the plugin
  # through the clipboard plugin's adapter).
  require "./desktop"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the share adapter for the current
  # target platform.
  module ShareAdapterFactory
    def self.create : ShareAdapter
      {% if flag?(:android) %}
        AndroidShareAdapter.new
      {% elsif flag?(:ios) %}
        IOsShareAdapter.new
      {% else %}
        DesktopShareAdapter.new
      {% end %}
    end
  end
end
