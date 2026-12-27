require "sysports"
require "./adapter"

module Positron::Plugins
  # Desktop network adapter: the getifaddrs walk (Linux/BSD/macOS)
  # resp. GetAdaptersAddresses (Windows) lives in the sysports shard.
  class DesktopNetworkAdapter < NetworkAdapter
    def self.from_shard(state : Sysports::Network::State) : NetworkState
      case state
      when Sysports::Network::State::Offline then NetworkState::Offline
      when Sysports::Network::State::Wifi    then NetworkState::Wifi
      when Sysports::Network::State::Wired   then NetworkState::Wired
      when Sysports::Network::State::Other   then NetworkState::Other
      else                                        NetworkState::Unknown
      end
    end

    def state : NetworkState
      DesktopNetworkAdapter.from_shard(Sysports::Network.state)
    end

    def wifi_enabled? : Bool?
      Sysports::Network.wifi_enabled?
    end
  end
end
