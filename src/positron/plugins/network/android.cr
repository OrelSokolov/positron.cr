require "log"
require "./adapter"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron::Plugins
  # Android network adapter: ConnectivityManager through the JNI
  # bridge. Bridge flags: -1 = unavailable, 0 = offline, 1 = Wi-Fi,
  # 2 = online over anything else (cellular, VPN, …). The Wi-Fi radio
  # state (WifiManager.isWifiEnabled) rides bit 4 (value +4).
  class AndroidNetworkAdapter < NetworkAdapter
    Log = ::Log.for("positron.plugins.network")

    private def bridge : Positron::Adapters::Android::LibJNI::JObject
      Positron::Adapters::Android::LibShim.positron_shim_bridge
    end

    def state : NetworkState
      case flags
      when .nil? then NetworkState::Unknown
      when 1     then NetworkState::Wifi
      when 2     then NetworkState::Other
      else            NetworkState::Offline
      end
    end

    def wifi_enabled? : Bool?
      f = flags
      return nil if f.nil? || f < 0
      (f & 4) != 0
    end

    private def flags : Int32?
      Positron::Adapters::Android::JNI.instance
        .call_int(bridge, "networkState", "()I")
    rescue ex
      Log.error(exception: ex) { "networkState failed" }
      nil
    end
  end
end
