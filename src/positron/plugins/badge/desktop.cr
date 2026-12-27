require "./adapter"

module Positron::Plugins
  # Windows/Linux badge adapter: no equivalent surface (the taskbar
  # overlay needs ITaskbarList3 + an icon handle; launcher badges are
  # OEM-specific) — unsupported, honest no-op. Android's launcher
  # badges are driven by notification channels, not apps.
  class DesktopBadgeAdapter < BadgeAdapter
    def supported? : Bool
      false
    end

    def set(count : Int32) : Bool
      false
    end
  end
end
