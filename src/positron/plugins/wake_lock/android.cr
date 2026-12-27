require "log"
require "./adapter"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron::Plugins
  # Android wake_lock adapter: FLAG_KEEP_SCREEN_ON on the Activity
  # window through the JNI bridge (UI marshalling on the Java side).
  class AndroidWakeLockAdapter < WakeLockAdapter
    Log = ::Log.for("positron.plugins.wake_lock")

    private def bridge : Positron::Adapters::Android::LibJNI::JObject
      Positron::Adapters::Android::LibShim.positron_shim_bridge
    end

    def acquire(reason : String) : Bool
      keep_screen_on(true)
    end

    def release : Nil
      keep_screen_on(false)
    end

    def held? : Bool
      @held
    end

    private def keep_screen_on(on : Bool) : Bool
      jni = Positron::Adapters::Android::JNI.instance
      ok = jni.call_bool(bridge, "keepScreenOn", "(Z)Z",
        [on ? 1_i64 : 0_i64])
      @held = on if ok
      ok
    rescue ex
      Log.error(exception: ex) { "keep_screen_on failed" }
      false
    end

    @held = false
  end
end
