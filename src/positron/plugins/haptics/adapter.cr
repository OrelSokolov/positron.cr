module Positron::Plugins
  # Platform seam for the haptics plugin: vibration / tap feedback.
  #
  # Tap styles (Android: amplitude/duration presets; iOS:
  # UIImpactFeedbackStyle) — shared vocabulary with egui.cr.
  module HapticsStyle
    STYLE_LIGHT     = 0
    STYLE_MEDIUM    = 1
    STYLE_HEAVY     = 2
    STYLE_SELECTION = 3
  end

  abstract class HapticsAdapter
    # Whether the platform has a haptics surface.
    abstract def supported? : Bool

    # A style preset — the idiomatic call for touch feedback.
    abstract def tap(style : Int32) : Nil

    # One vibration of `ms` milliseconds (a plain timed buzz); where
    # the platform has no timed buzz (iOS) a medium impact approximates.
    abstract def vibrate(ms : Int32) : Nil
  end
end
