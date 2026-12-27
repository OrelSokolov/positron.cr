require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Share plugin: the platform share sheet (egui.cr
  # SystemPorts::Share parity, plugins.txt #12).
  #
  # Exposes to the frontend:
  #   - share.text({ subject, text }) → Bool
  #   - share.supported()             → Bool
  #
  # Android raises the ACTION_SEND chooser, iOS presents
  # UIActivityViewController. Desktops have no share sheet: the
  # documented "best effort" fallback copies the text to the
  # clipboard (when the clipboard plugin is registered) so the user
  # can paste it anywhere. Fire-and-forget — the call never waits for
  # the user to finish sharing.
  class Share < Positron::Plugin
    @adapter : ShareAdapter

    def initialize
      @adapter = ShareAdapterFactory.create
    end

    def name : String
      "share"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "share.text" => Positron::CommandManifest.new(
          name: "share.text",
          args: [
            Positron::ArgumentManifest.new(name: "subject", type: "String"),
            Positron::ArgumentManifest.new(name: "text", type: "String"),
          ],
          returns: "Bool",
        ),
        "share.supported" => Positron::CommandManifest.new(
          name: "share.supported",
          returns: "Bool",
        ),
      }
    end

    # Desktop fallback wiring: hand the adapter a proc into the
    # clipboard plugin (registered apps only; without a clipboard
    # plugin the desktop fallback reports false). Mobile targets have
    # no DesktopShareAdapter (the factory wires their own bridges) —
    # the clipboard fallback is a desktop concept anyway.
    def on_ready(host : Positron::Host)
      {% unless flag?(:android) || flag?(:ios) %}
        if @adapter.is_a?(DesktopShareAdapter) && (clip = host.plugins["clipboard"]?)
          if clip.is_a?(Clipboard)
            @adapter.as(DesktopShareAdapter).clipboard = ->(text : String) {
              clip.write_text(text)
            }
          end
        end
      {% end %}
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      registry.register("share.text") do |request|
        subject = request.args["subject"]?.try(&.as_s?) || ""
        text = request.args["text"]?.try(&.as_s?) || ""
        ok = @adapter.share_text(subject, text)
        Positron::CommandResult.new(
          success: true,
          data: JSON.parse(ok.to_json)
        )
      end

      registry.register("share.supported") do |_request|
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
