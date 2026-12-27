require "log"
require "./adapter"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron::Plugins
  # Android shell adapter: ACTION_VIEW through the JNI bridge
  # (PositronBridge in android/src/com/positron/shim/PositronActivity.java).
  #
  # open_url resolves any http/https URL through the default browser;
  # reveal/open_path only work for content:// document URIs (SAF
  # picks) — real paths are unviewable (app-private dirs are closed
  # to the file manager since Android 11, file:// URIs are
  # FileUriExposedException) and return false.
  class AndroidShellAdapter < ShellAdapter
    Log = ::Log.for("positron.plugins.shell")

    private def bridge : Positron::Adapters::Android::LibJNI::JObject
      Positron::Adapters::Android::LibShim.positron_shim_bridge
    end

    def open_url(url : String) : Bool
      jni = Positron::Adapters::Android::JNI.instance
      jni.call_bool(bridge, "openUrl", "(Ljava/lang/String;)Z",
        [jni.to_java(url).address.to_i64])
    rescue ex
      Log.error(exception: ex) { "open_url failed" }
      false
    end

    def reveal(path : String) : Bool
      return false unless path.starts_with?("content://")
      jni = Positron::Adapters::Android::JNI.instance
      jni.call_bool(bridge, "viewDir", "(Ljava/lang/String;)Z",
        [jni.to_java(path).address.to_i64])
    rescue ex
      Log.error(exception: ex) { "reveal failed" }
      false
    end

    def open_path(path : String) : Bool
      return false unless path.starts_with?("content://")
      jni = Positron::Adapters::Android::JNI.instance
      jni.call_bool(bridge, "viewFile", "(Ljava/lang/String;)Z",
        [jni.to_java(path).address.to_i64])
    rescue ex
      Log.error(exception: ex) { "open_path failed" }
      false
    end
  end
end
