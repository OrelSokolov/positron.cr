require "log"
require "./desktop"
require "../../adapters/macos/objc"

module Positron::Plugins
  # macOS network adapter: the sysports getifaddrs walk, plus the
  # Wi-Fi classifier AF_LINK cannot provide — on modern macOS the
  # Wi-Fi device reports IFT_ETHER like every other en-interface, so
  # the system's own CoreWLAN list (CWInterface.interfaceNames) is the
  # authority. The framework is pulled in through dlopen (no
  # link-time dependency) and enumerated through the pure-Crystal ObjC
  # layer — the same trick egui.cr's system port uses, minus its own
  # objc_msgSend declaration (positron's one-fun-per-C-symbol rule).
  class MacOSNetworkAdapter < DesktopNetworkAdapter
    OBJC = Positron::Adapters::MacOS::ObjC
    Log  = ::Log.for("positron.plugins.network")

    RTLD_LAZY = 0x1

    # dlopen lives in libSystem — a new C symbol, no clash with the
    # objc.cr declarations.
    lib LibDlNet
      fun dlopen(path : UInt8*, mode : Int32) : Void*
    end

    def initialize
      Sysports::Network.use_wifi_classifier { darwin_wifi_names }
    end

    def state : NetworkState
      super
    end

    # The system's Wi-Fi interface names, memoized — the hardware
    # port set changes on dock/undock, not between polls.
    # objectEnumerator (not objectAtIndex:): interfaceNames returns an
    # NSSet on modern macOS, and an unrecognized selector kills the
    # whole process.
    private def darwin_wifi_names : Set(String)
      @wifi_names ||= begin
        names = Set(String).new
        LibDlNet.dlopen(
          "/System/Library/Frameworks/CoreWLAN.framework/CoreWLAN",
          RTLD_LAZY)
        cls = OBJC.cls("CWInterface")
        unless cls.null?
          set = OBJC.send0(cls, OBJC.sel("interfaceNames"))
          enumr = OBJC.send0(set, OBJC.sel("objectEnumerator"))
          until (obj = OBJC.send0(enumr, OBJC.sel("nextObject"))).null?
            name = OBJC.to_s(obj)
            names << name if name
          end
        end
        names
      rescue ex
        Log.error(exception: ex) { "CoreWLAN classifier failed" }
        Set(String).new
      end
    end

    @wifi_names : Set(String)?
  end
end
