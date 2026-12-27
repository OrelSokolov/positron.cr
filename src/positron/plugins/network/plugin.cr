require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Network plugin: the OS's connectivity answer (egui.cr
  # SystemPorts::Network parity).
  #
  # Exposes to the frontend:
  #   - network.state()         → "offline" | "wifi" | "wired" | "other" | "unknown"
  #   - network.online()        → Bool
  #   - network.wifi_enabled()  → Bool | null (radio switch)
  #
  # A synchronous poll — the frontend calls it when a screen needs it
  # (and may cache it in `state.network.state` from hydration).
  # Platform adapters live in `src/positron/plugins/network/` and are
  # selected at compile time by `NetworkAdapterFactory`; the desktop
  # walk is shared with egui.cr through the sysports shard.
  class Network < Positron::Plugin
    @adapter : NetworkAdapter

    def initialize
      @adapter = NetworkAdapterFactory.create
    end

    def name : String
      "network"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "network.state" => Positron::CommandManifest.new(
          name: "network.state",
          returns: "String",
        ),
        "network.online" => Positron::CommandManifest.new(
          name: "network.online",
          returns: "Bool",
        ),
        "network.wifi_enabled" => Positron::CommandManifest.new(
          name: "network.wifi_enabled",
          returns: "Bool?",
        ),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      registry.register("network.state") do |_request|
        label = @adapter.state.to_label
        set_state("state", label)
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(label.to_json)
        )
      end

      registry.register("network.online") do |_request|
        online = network_online?
        set_state("online", online)
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(online.to_json)
        )
      end

      registry.register("network.wifi_enabled") do |_request|
        enabled = @adapter.wifi_enabled?
        data = enabled.nil? ? JSON.parse("null") : JSON.parse(enabled.to_json)
        Positron::CommandResult.new(success: true, data: data)
      end
    end

    def state : Hash(String, JSON::Any)
      {
        "state"  => JSON.parse(@adapter.state.to_label.to_json),
        "online" => JSON.parse(network_online?.to_json),
      }
    end

    private def network_online? : Bool
      case @adapter.state
      when NetworkState::Wifi, NetworkState::Wired, NetworkState::Other then true
      else                                                                   false
      end
    end
  end
end
