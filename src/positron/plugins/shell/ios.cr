require "log"
require "./adapter"
require "../../adapters/ios/objc"

module Positron::Plugins
  # iOS shell adapter: UIApplication.openURL through the UIKit ObjC
  # layer. Reveal/open_path have no iOS counterpart (no user-visible
  # file manager for sandbox paths) — they answer false, matching the
  # egui system port contract.
  class IOsShellAdapter < ShellAdapter
    ObjC = Positron::Adapters::IOS::ObjC
    Log  = ::Log.for("positron.plugins.shell")

    def open_url(url : String) : Bool
      app = ObjC.send0(ObjC.cls("UIApplication"), ObjC.sel("sharedApplication"))
      return false if app.null?
      # openURL: (returns BOOL, pre-iOS10 API) — still available and
      # the only one reachable without block plumbing.
      ObjC.send1_b(app, ObjC.sel("openURL:"), ObjC.nsstr(url))
    rescue ex
      Log.error(exception: ex) { "open_url failed" }
      false
    end

    def reveal(path : String) : Bool
      false
    end

    def open_path(path : String) : Bool
      false
    end
  end
end
