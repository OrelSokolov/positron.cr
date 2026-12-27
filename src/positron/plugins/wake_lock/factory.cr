require "./adapter"

# Platform adapter sources are gated by target flags so their @[Link]
# annotations never reach foreign builds.
{% if flag?(:android) %}
  require "./android"
{% elsif flag?(:ios) %}
  require "./ios"
{% else %}
  # Linux / macOS / Windows: the sysports shard owns the native path
  # (IOPMAssertion / SetThreadExecutionState / D-Bus inhibition).
  require "./desktop"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the wake_lock adapter for the
  # current target platform.
  module WakeLockAdapterFactory
    def self.create : WakeLockAdapter
      {% if flag?(:android) %}
        AndroidWakeLockAdapter.new
      {% elsif flag?(:ios) %}
        IOsWakeLockAdapter.new
      {% else %}
        DesktopWakeLockAdapter.new
      {% end %}
    end
  end
end
