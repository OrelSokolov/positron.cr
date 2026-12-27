require "json"
require "base64"
require "log"
require "sysports"

module Positron::Plugins
  # Microphone capture plugin (egui.cr SystemPorts::Microphone parity,
  # plugins.txt #24).
  #
  # Exposes to the frontend (pull model — the frontend polls at its
  # own cadence; the runner's ring drops the newest frames when the
  # consumer reads slower than the mic delivers, never blocks):
  #   - microphone.open({sampleRate?, channels?}) → {id, sampleRate,
  #     channels} | null (null: unsupported / no mic / permission
  #     refused — reason in microphone.last_error)
  #   - microphone.available({id}) → {frames}
  #   - microphone.read({id}) → {frames, data} — f32 interleaved PCM,
  #     base64-encoded; empty data when nothing was captured yet
  #   - microphone.stop({id}) / microphone.start({id}) / microphone.close({id})
  #   - microphone.supported() → Bool
  #   - microphone.last_error() → String | null
  #
  # OPT-IN, like the audio plugin: the native capture (minaudio)
  # links only when the app requires the runner —
  #
  #   require "positron/plugins/audio/runner"      # native engine (links C)
  #   require "positron/plugins/microphone/plugin" # this plugin
  #
  # PCM rides the JSON bridge as base64 — fine for recorder clips and
  # level meters; high-rate binary streaming belongs on the virtual
  # HTTP host (the camera plugin's latest_frame pattern), future work.
  #
  # macOS TCC: a bare dev binary inherits the terminal's identity —
  # the OS mic prompt never shows for the app itself; run from a
  # bundled .app (see the runner's file comment).
  class Microphone < Positron::Plugin
    def name : String
      "microphone"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      id_arg = Positron::ArgumentManifest.new(name: "id", type: "Int32")
      rate_arg = Positron::ArgumentManifest.new(name: "sampleRate", type: "Int32")
      channels_arg = Positron::ArgumentManifest.new(name: "channels", type: "Int32")

      {
        "microphone.open" => Positron::CommandManifest.new(
          name: "microphone.open", args: [rate_arg, channels_arg], returns: "Object"),
        "microphone.available" => Positron::CommandManifest.new(
          name: "microphone.available", args: [id_arg], returns: "Object"),
        "microphone.read" => Positron::CommandManifest.new(
          name: "microphone.read", args: [id_arg], returns: "Object"),
        "microphone.stop" => Positron::CommandManifest.new(
          name: "microphone.stop", args: [id_arg]),
        "microphone.start" => Positron::CommandManifest.new(
          name: "microphone.start", args: [id_arg]),
        "microphone.close" => Positron::CommandManifest.new(
          name: "microphone.close", args: [id_arg]),
        "microphone.supported" => Positron::CommandManifest.new(
          name: "microphone.supported", returns: "Bool"),
        "microphone.last_error" => Positron::CommandManifest.new(
          name: "microphone.last_error", returns: "String?"),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      register(registry, "microphone.open") do |args|
        rate = args["sampleRate"]?.try(&.as_i?) || 48_000
        channels = args["channels"]?.try(&.as_i?) || 1
        mic = Sysports::Microphone.open(sample_rate: rate, channels: channels)
        if mic
          @mics[mic.id] = mic
          JSON.parse({id: mic.id, sampleRate: rate, channels: channels}.to_json)
        else
          JSON.parse("null")
        end
      end

      register(registry, "microphone.available") do |args|
        id = args["id"]?.try(&.as_i?) || 0
        mic = @mics[id]?
        frames = mic.try(&.available_frames) || 0u64
        JSON.parse({frames: frames}.to_json)
      end

      register(registry, "microphone.read") do |args|
        id = args["id"]?.try(&.as_i?) || 0
        mic = @mics[id]?
        next JSON.parse({frames: 0, data: ""}.to_json) unless mic

        frames = (mic.not_nil!.available_frames || 0u64).to_i
        next JSON.parse({frames: 0, data: ""}.to_json) if frames <= 0

        channels = mic.not_nil!.channels
        # One read burst: up to ~100ms of frames, bounded.
        burst = {frames, 4_800}.min
        buf = Bytes.new(burst * channels * 4)
        got = mic.not_nil!.read(buf)
        if got > 0
          trimmed = got == burst ? buf : buf[0, got * channels * 4]
          JSON.parse({frames: got, data: Base64.strict_encode(trimmed)}.to_json)
        else
          JSON.parse({frames: 0, data: ""}.to_json)
        end
      end

      register(registry, "microphone.stop") do |args|
        control(args, &.stop)
        JSON.parse("{}")
      end

      register(registry, "microphone.start") do |args|
        control(args, &.start)
        JSON.parse("{}")
      end

      register(registry, "microphone.close") do |args|
        id = args["id"]?.try(&.as_i?) || 0
        if (mic = @mics.delete(id))
          mic.close
        end
        JSON.parse("{}")
      end

      register(registry, "microphone.supported") do |_args|
        JSON.parse(Sysports::Microphone.supported?.to_json)
      end

      register(registry, "microphone.last_error") do |_args|
        err = Sysports::Microphone.last_error
        err ? JSON.parse(err.to_json) : JSON.parse("null")
      end
    end

    def state : Hash(String, JSON::Any)
      {"supported" => JSON.parse(Sysports::Microphone.supported?.to_json)}
    end

    # --- host-side handle API (app code, not the frontend) ---

    # Open the default capture device; returns the Sysports::Microphone::Mic
    # handle (nil: unsupported / refused — reason in
    # Sysports::Microphone.last_error).
    def open_handle(sample_rate : Int32 = 48_000, channels : Int32 = 1)
      mic = Sysports::Microphone.open(sample_rate: sample_rate, channels: channels)
      @mics[mic.id] = mic if mic
      mic
    end

    def on_event(event : String, payload : JSON::Any)
      # Nothing yet — capture is pull-model.
    end

    @mics = {} of Int32 => Sysports::Microphone::Mic

    private def control(args : JSON::Any, &block : Sysports::Microphone::Mic -> _)
      id = args["id"]?.try(&.as_i?) || 0
      if (mic = @mics[id]?)
        block.call(mic)
      end
    end

    private def register(registry : Positron::CommandRegistry, name : String,
                         &block : JSON::Any -> _)
      registry.register(name) do |request|
        begin
          data = block.call(request.args)
          Positron::CommandResult.new(
            success: true,
            data: data.is_a?(JSON::Any) ? data : JSON.parse(data.to_json)
          )
        rescue ex
          Log.error { "#{name} failed: #{ex.message}" }
          Positron::CommandResult.new(
            success: false,
            data: JSON.parse("null"),
            error: "#{name} failed: #{ex.message}"
          )
        end
      end
    end
  end
end
