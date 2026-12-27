require "log"
require "./adapter"
require "../../adapters/ios/objc"

module Positron::Plugins
  # iOS wake_lock adapter: UIApplication.idleTimerDisabled through the
  # UIKit ObjC layer (the platform's keep-display-awake lever).
  class IOsWakeLockAdapter < WakeLockAdapter
    ObjC = Positron::Adapters::IOS::ObjC
    Log  = ::Log.for("positron.plugins.wake_lock")

    def acquire(reason : String) : Bool
      app = ObjC.send0(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"))
      return false if app.null?
      ObjC.send1(app, ObjC.sel("setIdleTimerDisabled:"), ObjC.int_arg(1))
      @held = true
      true
    rescue ex
      Log.error(exception: ex) { "acquire failed" }
      false
    end

    def release : Nil
      app = ObjC.send0(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"))
      return if app.null?
      ObjC.send1(app, ObjC.sel("setIdleTimerDisabled:"), ObjC.int_arg(0))
      @held = false
    rescue ex
      Log.error(exception: ex) { "release failed" }
    end

    def held? : Bool
      @held
    end

    @held = false
  end
end
