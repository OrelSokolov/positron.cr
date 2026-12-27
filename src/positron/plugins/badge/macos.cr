require "log"
require "./adapter"
require "../../adapters/macos/objc"

module Positron::Plugins
  # macOS badge adapter: the dock tile number —
  # NSApplication.dockTile.badgeLabel through the pure-Crystal ObjC
  # runtime layer. A bare dev binary inherits the terminal's dock
  # identity, so the badge lands on the terminal's tile; bundled apps
  # (.app via scripts/create_bundle.sh) get their own.
  class MacOSBadgeAdapter < BadgeAdapter
    OBJC = Positron::Adapters::MacOS::ObjC
    Log  = ::Log.for("positron.plugins.badge")

    def supported? : Bool
      true
    end

    def set(count : Int32) : Bool
      OBJC.with_autorelease_pool do
        app = OBJC.send0(OBJC.cls("NSApplication"), OBJC.sel("sharedApplication"))
        return false if app.null?
        tile = OBJC.send0(app, OBJC.sel("dockTile"))
        return false if tile.null?
        label = count > 0 ? OBJC.nsstr(count.clamp(0, 99_999).to_s) : Pointer(Void).null
        OBJC.send1(tile, OBJC.sel("setBadgeLabel:"), label)
        true
      end
    rescue ex
      Log.error(exception: ex) { "set failed" }
      false
    end
  end
end
