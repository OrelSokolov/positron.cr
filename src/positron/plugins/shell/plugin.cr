require "json"
require "log"
require "./adapter"
require "./factory"

module Positron::Plugins
  # Shell plugin: hand a URL or a file to the OS — the "open in the
  # default browser", "show in the file manager" and "open with the
  # default application" surface (egui.cr SystemPorts parity).
  #
  # Exposes to the frontend:
  #   - shell.open_url(url)      → Bool (default browser)
  #   - shell.reveal(path)       → Bool (file manager, item highlighted)
  #   - shell.open_path(path)    → Bool (default app, double-click)
  #
  # Platform adapters live in `src/positron/plugins/shell/` and are
  # selected at compile time by `ShellAdapterFactory`; the desktop
  # implementation is shared with egui.cr through the sysports shard.
  class Shell < Positron::Plugin
    @adapter : ShellAdapter

    def initialize
      @adapter = ShellAdapterFactory.create
    end

    def name : String
      "shell"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      {
        "shell.open_url" => Positron::CommandManifest.new(
          name: "shell.open_url",
          args: [Positron::ArgumentManifest.new(name: "url", type: "String")],
          returns: "Bool",
        ),
        "shell.reveal" => Positron::CommandManifest.new(
          name: "shell.reveal",
          args: [Positron::ArgumentManifest.new(name: "path", type: "String")],
          returns: "Bool",
        ),
        "shell.open_path" => Positron::CommandManifest.new(
          name: "shell.open_path",
          args: [Positron::ArgumentManifest.new(name: "path", type: "String")],
          returns: "Bool",
        ),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      register(registry, "shell.open_url") { |args| @adapter.open_url(str(args, "url")) }
      register(registry, "shell.reveal") { |args| @adapter.reveal(str(args, "path")) }
      register(registry, "shell.open_path") { |args| @adapter.open_path(str(args, "path")) }
    end

    private def register(registry : Positron::CommandRegistry, name : String,
                         &block : JSON::Any -> Bool)
      registry.register(name) do |request|
        begin
          ok = block.call(request.args)
          Positron::CommandResult.new(
            success: true,
            data: JSON.parse(ok.to_json)
          )
        rescue ex
          Log.error { "#{name} failed: #{ex.message}" }
          Positron::CommandResult.new(
            success: false,
            data: JSON.parse("false"),
            error: "#{name} failed: #{ex.message}"
          )
        end
      end
    end

    private def str(args : JSON::Any, key : String) : String
      args[key]?.try(&.as_s?) || ""
    end
  end
end
