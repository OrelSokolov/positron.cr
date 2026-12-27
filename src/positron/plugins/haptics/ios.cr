require "log"
require "./adapter"
require "../../adapters/ios/objc"

module Positron::Plugins
  # iOS haptics adapter: UIFeedbackGenerator through the UIKit ObjC
  # layer (IMP-proc-free — plain alloc/style/prepare/occur message
  # sends, no class-body proc initializers, the patched iOS Crystal
  # loses those).
  class IOsHapticsAdapter < HapticsAdapter
    ObjC = Positron::Adapters::IOS::ObjC
    Log  = ::Log.for("positron.plugins.haptics")

    def supported? : Bool
      true
    end

    def tap(style : Int32) : Nil
      case style
      when HapticsStyle::STYLE_SELECTION
        # The discreet tick for picker/value changes.
        gen = ObjC.send0(ObjC.cls("UISelectionFeedbackGenerator"), ObjC.sel("new"))
        return if gen.null?
        ObjC.send0(gen, ObjC.sel("prepare"))
        ObjC.send0(gen, ObjC.sel("selectionChanged"))
      else
        # UIImpactFeedbackStyle: 0 light, 1 medium, 2 heavy.
        gen = ObjC.send1(ObjC.cls("UIImpactFeedbackGenerator"),
          ObjC.sel("initWithStyle:"), ObjC.int_arg(style.clamp(0, 2)))
        return if gen.null?
        ObjC.send0(gen, ObjC.sel("prepare"))
        ObjC.send0(gen, ObjC.sel("impactOccurred"))
      end
    rescue ex
      Log.error(exception: ex) { "tap failed" }
    end

    def vibrate(ms : Int32) : Nil
      # iOS has no timed buzz; approximate with a medium impact (the
      # documented egui system-port contract).
      tap(HapticsStyle::STYLE_MEDIUM)
    end
  end
end
