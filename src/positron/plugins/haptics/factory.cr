require "./adapter"

# Platform adapter sources are gated by target flags.
{% if flag?(:android) %}
  require "./android"
{% elsif flag?(:ios) %}
  require "./ios"
{% else %}
  # Desktops: no haptics hardware surface.
  require "./desktop"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the haptics adapter for the
  # current target platform.
  module HapticsAdapterFactory
    def self.create : HapticsAdapter
      {% if flag?(:android) %}
        AndroidHapticsAdapter.new
      {% elsif flag?(:ios) %}
        IOsHapticsAdapter.new
      {% else %}
        DesktopHapticsAdapter.new
      {% end %}
    end
  end
end
