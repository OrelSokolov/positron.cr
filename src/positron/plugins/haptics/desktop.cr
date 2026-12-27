require "./adapter"

module Positron::Plugins
  # Desktop haptics adapter: no hardware surface — silent no-op, the
  # frontend calls unconditionally and simply gets nothing.
  class DesktopHapticsAdapter < HapticsAdapter
    def supported? : Bool
      false
    end

    def tap(style : Int32) : Nil
    end

    def vibrate(ms : Int32) : Nil
    end
  end
end
