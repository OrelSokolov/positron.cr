require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Wake lock plugin: keep the display from sleeping while the app is
  # in a "watching" state (video playback, a timer running) — the
  # egui.cr SystemPorts::WakeLock parity surface.
  #
  # Exposes to the frontend:
  #   - wake_lock.acquire(reason?) → Bool
  #   - wake_lock.release()
  #   - wake_lock.held()           → Bool
  #
  # Platform adapters live in `src/positron/plugins/wake_lock/` and
  # are selected at compile time by `WakeLockAdapterFactory`; the
  # desktop implementation is shared with egui.cr through the
  # sysports shard.
  class WakeLock < Positron::Plugin
    @adapter : WakeLockAdapter

    def initialize
      @adapter = WakeLockAdapterFactory.create
    end

    def name : String
      "wake_lock"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "wake_lock.acquire" => Positron::CommandManifest.new(
          name: "wake_lock.acquire",
          args: [Positron::ArgumentManifest.new(name: "reason", type: "String")],
          returns: "Bool",
        ),
        "wake_lock.release" => Positron::CommandManifest.new(
          name: "wake_lock.release"
        ),
        "wake_lock.held" => Positron::CommandManifest.new(
          name: "wake_lock.held",
          returns: "Bool",
        ),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      registry.register("wake_lock.acquire") do |request|
        reason = request.args["reason"]?.try(&.as_s?) || "app in use"
        ok = @adapter.acquire(reason)
        set_state("held", ok)
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(ok.to_json)
        )
      end

      registry.register("wake_lock.release") do |_request|
        @adapter.release
        set_state("held", @adapter.held?)
        Positron::CommandResult.new(success: true, data: JSON.parse("{}"))
      end

      registry.register("wake_lock.held") do |_request|
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(@adapter.held?.to_json)
        )
      end
    end

    def state : Hash(String, JSON::Any)
      {"held" => JSON.parse(@adapter.held?.to_json)}
    end
  end
end
