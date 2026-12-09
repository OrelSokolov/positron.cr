require "./adapter"

# Platform adapter sources are gated by target flags (same pattern as
# the clipboard factory) so platform-only @[Link]/ObjC code never
# reaches other builds.
{% if flag?(:ios) %}
  require "./ios"
{% end %}
{% if flag?(:darwin) && !flag?(:ios) %}
  require "./macos"
{% end %}
{% if flag?(:android) %}
  require "./android"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the native camera adapter for the
  # current target platform.
  module CameraAdapterFactory
    def self.create : CameraAdapter
      {% if flag?(:ios) %}
        IOSCameraAdapter.new
      {% elsif flag?(:darwin) && !flag?(:ios) %}
        MacosCameraAdapter.new
      {% elsif flag?(:android) %}
        AndroidCameraAdapter.new
      {% else %}
        UnsupportedCameraAdapter.new
      {% end %}
    end
  end
end
