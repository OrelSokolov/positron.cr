require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Badge plugin: the app icon's notification count (egui.cr
  # SystemPorts::Badge parity) — the dock tile number on macOS, the
  # home-screen icon number on iOS.
  #
  # Exposes to the frontend:
  #   - badge.set(count)   → Bool (0 or clear removes it)
  #   - badge.clear()
  #   - badge.supported()  → Bool
  #
  # The initial state slice carries `supported` so the frontend can
  # hide the option where the platform has no badge surface.
  class Badge < Positron::Plugin
    @adapter : BadgeAdapter

    def initialize
      @adapter = BadgeAdapterFactory.create
    end

    def name : String
      "badge"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "badge.set" => Positron::CommandManifest.new(
          name: "badge.set",
          args: [Positron::ArgumentManifest.new(name: "count", type: "Int32")],
          returns: "Bool",
        ),
        "badge.clear" => Positron::CommandManifest.new(
          name: "badge.clear"
        ),
        "badge.supported" => Positron::CommandManifest.new(
          name: "badge.supported",
          returns: "Bool",
        ),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      registry.register("badge.set") do |request|
        count = request.args["count"]?.try(&.as_i?) || 0
        ok = @adapter.set(count)
        set_state("count", count) if ok
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(ok.to_json)
        )
      end

      registry.register("badge.clear") do |_request|
        @adapter.set(0)
        set_state("count", 0)
        Positron::CommandResult.new(success: true, data: JSON.parse("{}"))
      end

      registry.register("badge.supported") do |_request|
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(@adapter.supported?.to_json)
        )
      end
    end

    def state : Hash(String, JSON::Any)
      {"supported" => JSON.parse(@adapter.supported?.to_json)}
    end
  end
end
