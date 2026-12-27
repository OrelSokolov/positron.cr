require "log"
require "./adapter"
require "../../adapters/ios/objc"

module Positron::Plugins
  # iOS badge adapter: UIApplication.applicationIconBadgeNumber
  # through the UIKit ObjC layer.
  class IOsBadgeAdapter < BadgeAdapter
    ObjC = Positron::Adapters::IOS::ObjC
    Log  = ::Log.for("positron.plugins.badge")

    def supported? : Bool
      true
    end

    def set(count : Int32) : Bool
      app = ObjC.send0(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"))
      return false if app.null?
      ObjC.send1(app, ObjC.sel("setApplicationIconBadgeNumber:"), ObjC.int_arg(count.clamp(0, 99_999)))
      true
    rescue ex
      Log.error(exception: ex) { "set failed" }
      false
    end
  end
end
