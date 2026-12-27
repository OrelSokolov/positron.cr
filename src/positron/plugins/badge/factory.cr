require "./adapter"

# Platform adapter sources are gated by target flags.
{% if flag?(:darwin) && !flag?(:ios) %}
  require "./macos"
{% elsif flag?(:ios) %}
  require "./ios"
{% else %}
  # Windows / Linux / Android: no badge surface (launcher badges on
  # Android are driven by notification channels, not apps).
  require "./desktop"
{% end %}

module Positron::Plugins
  # Compile-time factory that picks the badge adapter for the current
  # target platform.
  module BadgeAdapterFactory
    def self.create : BadgeAdapter
      {% if flag?(:darwin) && !flag?(:ios) %}
        MacOSBadgeAdapter.new
      {% elsif flag?(:ios) %}
        IOsBadgeAdapter.new
      {% else %}
        DesktopBadgeAdapter.new
      {% end %}
    end
  end
end
