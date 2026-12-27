# Haptics: vibration / tap feedback. The shard carries the style
# vocabulary and the fail-soft contract; the hardware lives behind an
# installable runner (Android Vibrator through the host's JNI bridge,
# iOS UIFeedbackGenerator through its ObjC shim). Desktops and
# headless builds are a silent no-op: UI code calls the port
# unconditionally and simply gets nothing where no hardware exists.
#
# Fire-and-forget, never blocks, never raises.

module Sysports
  module Haptics
    # Tap styles (Android: amplitude/duration presets; iOS:
    # UIImpactFeedbackStyle). :selection is the discreet tick for
    # picker/value changes (UISelectionFeedbackGenerator).
    STYLE_LIGHT     = 0
    STYLE_MEDIUM    = 1
    STYLE_HEAVY     = 2
    STYLE_SELECTION = 3

    # Native runner installed by the embedding framework: (style, ms).
    @@runner : Proc(Int32, Int32, Nil)?

    def self.use_runner(&runner : Int32, Int32 -> Nil) : Nil
      @@runner = runner
    end

    # Drop the installed runner (spec hygiene).
    def self.use_runner : Nil
      @@runner = nil
    end

    def self.supported? : Bool
      !!@@runner
    end

    # One vibration of `ms` milliseconds (a plain timed buzz).
    def self.vibrate(ms : Int32 = 30) : Nil
      @@runner.try &.call(STYLE_MEDIUM, ms)
    rescue
    end

    # A style preset — the idiomatic call for touch feedback.
    def self.tap(style : Int32 = STYLE_LIGHT) : Nil
      @@runner.try &.call(style, 0)
    rescue
    end
  end
end
