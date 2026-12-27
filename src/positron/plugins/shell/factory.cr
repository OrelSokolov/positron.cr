require "./adapter"

# Platform adapter sources are gated by target flags so their @[Link]
# annotations never reach foreign builds.
{% if flag?(:android) %}
  require "./android"
{% elsif flag?(:ios) %}
  require "./ios"
{% else %}
  # Linux / macOS / Windows: the sysports shard carries the whole
  # desktop surface (xdg-open / open / ShellExecuteW).
  require "./desktop"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the shell adapter for the current
  # target platform.
  module ShellAdapterFactory
    def self.create : ShellAdapter
      {% if flag?(:android) %}
        AndroidShellAdapter.new
      {% elsif flag?(:ios) %}
        IOsShellAdapter.new
      {% else %}
        DesktopShellAdapter.new
      {% end %}
    end
  end
end
