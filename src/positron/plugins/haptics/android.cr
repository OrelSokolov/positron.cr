require "log"
require "./adapter"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron::Plugins
  # Android haptics adapter: the Vibrator service through the JNI
  # bridge (the VIBRATE permission is a normal one — no runtime
  # dialog). UI marshalling is a non-issue: the vibrator is not UI
  # state, the bridge method may run on the calling thread.
  class AndroidHapticsAdapter < HapticsAdapter
    Log = ::Log.for("positron.plugins.haptics")

    private def bridge : Positron::Adapters::Android::LibJNI::JObject
      Positron::Adapters::Android::LibShim.positron_shim_bridge
    end

    def supported? : Bool
      true
    end

    def tap(style : Int32) : Nil
      trigger(style, 0)
    end

    def vibrate(ms : Int32) : Nil
      trigger(HapticsStyle::STYLE_MEDIUM, ms)
    end

    private def trigger(style : Int32, ms : Int32) : Nil
      jni = Positron::Adapters::Android::JNI.instance
      jni.call_void(bridge, "haptic", "(II)V", [style.to_i64, ms.to_i64])
    rescue ex
      # Fire-and-forget contract: never blocks, never raises.
      Log.error(exception: ex) { "haptic failed" }
    end
  end
end
