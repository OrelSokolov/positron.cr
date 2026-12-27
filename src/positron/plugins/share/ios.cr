require "log"
require "./adapter"
require "../../adapters/ios/objc"

module Positron::Plugins
  # iOS share adapter: UIActivityViewController presented over the
  # app's root view controller through the UIKit ObjC layer.
  class IOsShareAdapter < ShareAdapter
    ObjC = Positron::Adapters::IOS::ObjC
    Log  = ::Log.for("positron.plugins.share")

    def supported? : Bool
      true
    end

    def share_text(subject : String, text : String) : Bool
      # The items array carries the subject and the body (the leading
      # line doubles as the share title where iOS shows one).
      items = ObjC.send1(ObjC.cls("NSArray"), ObjC.sel("arrayWithObject:"),
        ObjC.nsstr(subject))
      items = ObjC.send1(items, ObjC.sel("arrayByAddingObject:"), ObjC.nsstr(text))

      controller = ObjC.send2(ObjC.cls("UIActivityViewController"),
        ObjC.sel("initWithActivityItems:applicationActivities:"), items,
        Pointer(Void).null)
      return false if controller.null?

      app = ObjC.send0(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"))
      return false if app.null?
      window = ObjC.send0(ObjC.send0(app, ObjC.sel("delegate")), ObjC.sel("window"))
      return false if window.null?
      vc = ObjC.send0(window, ObjC.sel("rootViewController"))
      return false if vc.null?
      ObjC.send2(vc, ObjC.sel("presentViewController:animated:completion:"),
        controller, ObjC.int_arg(1))
      true
    rescue ex
      Log.error(exception: ex) { "share_text failed" }
      false
    end
  end
end
