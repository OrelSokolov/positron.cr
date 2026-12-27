require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Haptics plugin: vibration / tap feedback (egui.cr
  # SystemPorts::Haptics parity).
  #
  # Exposes to the frontend:
  #   - haptics.tap(style?)     style: "light"|"medium"|"heavy"|"selection"
  #   - haptics.vibrate(ms?)
  #   - haptics.supported()     → Bool
  #
  # Desktops and headless builds are a silent no-op: the frontend
  # calls unconditionally and simply gets nothing where no hardware
  # exists. Fire-and-forget — never blocks, never rejects.
  class Haptics < Positron::Plugin
    @adapter : HapticsAdapter

    def initialize
      @adapter = HapticsAdapterFactory.create
    end

    def name : String
      "haptics"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "haptics.tap" => Positron::CommandManifest.new(
          name: "haptics.tap",
          args: [Positron::ArgumentManifest.new(name: "style", type: "String")],
        ),
        "haptics.vibrate" => Positron::CommandManifest.new(
          name: "haptics.vibrate",
          args: [Positron::ArgumentManifest.new(name: "ms", type: "Int32")],
        ),
        "haptics.supported" => Positron::CommandManifest.new(
          name: "haptics.supported",
          returns: "Bool",
        ),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      registry.register("haptics.tap") do |request|
        style = style_from_label(str(request.args, "style"))
        @adapter.tap(style)
        Positron::CommandResult.new(success: true, data: JSON.parse("{}"))
      end

      registry.register("haptics.vibrate") do |request|
        ms = request.args["ms"]?.try(&.as_i?) || 30
        @adapter.vibrate(ms)
        Positron::CommandResult.new(success: true, data: JSON.parse("{}"))
      end

      registry.register("haptics.supported") do |_request|
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(@adapter.supported?.to_json)
        )
      end
    end

    def state : Hash(String, JSON::Any)
      {"supported" => JSON.parse(@adapter.supported?.to_json)}
    end

    private def style_from_label(label : String) : Int32
      case label
      when "medium"    then HapticsStyle::STYLE_MEDIUM
      when "heavy"     then HapticsStyle::STYLE_HEAVY
      when "selection" then HapticsStyle::STYLE_SELECTION
      else                  HapticsStyle::STYLE_LIGHT
      end
    end

    private def str(args : JSON::Any, key : String) : String
      args[key]?.try(&.as_s?) || ""
    end
  end
end
