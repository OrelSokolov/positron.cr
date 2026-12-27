require "log"
require "./adapter"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron::Plugins
  # Android share adapter: the ACTION_SEND chooser through the JNI
  # bridge (the chooser dialog runs on the UI thread — the Java side
  # marshals; the bridge call itself returns immediately).
  class AndroidShareAdapter < ShareAdapter
    Log = ::Log.for("positron.plugins.share")

    private def bridge : Positron::Adapters::Android::LibJNI::JObject
      Positron::Adapters::Android::LibShim.positron_shim_bridge
    end

    def supported? : Bool
      true
    end

    def share_text(subject : String, text : String) : Bool
      jni = Positron::Adapters::Android::JNI.instance
      jni.call_bool(bridge, "shareText", "(Ljava/lang/String;Ljava/lang/String;)Z",
        [jni.to_java(subject).address.to_i64, jni.to_java(text).address.to_i64])
    rescue ex
      Log.error(exception: ex) { "share_text failed" }
      false
    end
  end
end
