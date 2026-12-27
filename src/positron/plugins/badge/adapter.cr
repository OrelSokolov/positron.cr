module Positron::Plugins
  # Platform seam for the badge plugin: the app icon's notification
  # count (dock tile on macOS, home-screen icon on iOS).
  abstract class BadgeAdapter
    # Whether this platform shows a badge at all — for UI that wants
    # to hide the option.
    abstract def supported? : Bool

    # Show `count` on the app icon; 0 clears it. Returns false on
    # unsupported platforms.
    abstract def set(count : Int32) : Bool
  end
end
