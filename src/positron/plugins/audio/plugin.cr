require "json"
require "log"
require "sysports"

module Positron::Plugins
  # Audio playback plugin (egui.cr SystemPorts::Audio parity,
  # plugins.txt #27).
  #
  # Exposes to the frontend:
  #   - audio.play({path, volume?, loop?, bus?})     → Bool (fire-and-forget)
  #   - audio.play_stream({path, volume?, loop?, bus?}) → {id} | null
  #   - audio.stop({id}) / audio.stop_all()
  #   - audio.set_volume({id, volume}) / audio.pause({id}) / audio.resume({id})
  #   - audio.playing({id}) → Bool
  #   - audio.position({id}) → {cursor, length} (seconds)
  #   - audio.sample_load({path})   → {id} | null   (decode once)
  #   - audio.sample_play({id, volume?, loop?, bus?}) → {id} | null
  #   - audio.sample_release({id})
  #   - audio.bus_volume({bus, volume}) / audio.bus_pause({bus, paused})
  #     / audio.bus_stop({bus})
  #   - audio.master_volume({volume}) / audio.pause_all() / audio.resume_all()
  #   - audio.supported() → Bool / audio.last_error() → String | null
  #
  # OPT-IN, like the sqlite plugin: the native engine (minaudio) links
  # only when the app requires the runner —
  #
  #   require "positron/plugins/audio/runner"   # native engine (links C)
  #   require "positron/plugins/audio/plugin"   # this plugin
  #
  # Without the runner everything is an honest no-op (headless builds,
  # specs) and refusals surface through audio.last_error.
  class AudioPlugin < Positron::Plugin
    def name : String
      "audio"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      path_arg = Positron::ArgumentManifest.new(name: "path", type: "String")
      volume_arg = Positron::ArgumentManifest.new(name: "volume", type: "Float32")
      loop_arg = Positron::ArgumentManifest.new(name: "loop", type: "Bool")
      bus_arg = Positron::ArgumentManifest.new(name: "bus", type: "String")
      id_arg = Positron::ArgumentManifest.new(name: "id", type: "Int32")

      {
        "audio.play" => Positron::CommandManifest.new(
          name: "audio.play", args: [path_arg, volume_arg, loop_arg, bus_arg], returns: "Bool"),
        "audio.play_stream" => Positron::CommandManifest.new(
          name: "audio.play_stream", args: [path_arg, volume_arg, loop_arg, bus_arg], returns: "Object"),
        "audio.stop" => Positron::CommandManifest.new(
          name: "audio.stop", args: [id_arg]),
        "audio.stop_all"   => Positron::CommandManifest.new(name: "audio.stop_all"),
        "audio.set_volume" => Positron::CommandManifest.new(
          name: "audio.set_volume", args: [id_arg, volume_arg]),
        "audio.pause" => Positron::CommandManifest.new(
          name: "audio.pause", args: [id_arg]),
        "audio.resume" => Positron::CommandManifest.new(
          name: "audio.resume", args: [id_arg]),
        "audio.playing" => Positron::CommandManifest.new(
          name: "audio.playing", args: [id_arg], returns: "Bool"),
        "audio.position" => Positron::CommandManifest.new(
          name: "audio.position", args: [id_arg], returns: "Object"),
        "audio.sample_load" => Positron::CommandManifest.new(
          name: "audio.sample_load", args: [path_arg], returns: "Object"),
        "audio.sample_play" => Positron::CommandManifest.new(
          name: "audio.sample_play", args: [id_arg, volume_arg, loop_arg, bus_arg], returns: "Object"),
        "audio.sample_release" => Positron::CommandManifest.new(
          name: "audio.sample_release", args: [id_arg]),
        "audio.bus_volume" => Positron::CommandManifest.new(
          name: "audio.bus_volume", args: [
          Positron::ArgumentManifest.new(name: "bus", type: "String"), volume_arg,
        ]),
        "audio.bus_pause" => Positron::CommandManifest.new(
          name: "audio.bus_pause", args: [
          Positron::ArgumentManifest.new(name: "bus", type: "String"),
          Positron::ArgumentManifest.new(name: "paused", type: "Bool"),
        ]),
        "audio.bus_stop" => Positron::CommandManifest.new(
          name: "audio.bus_stop", args: [
          Positron::ArgumentManifest.new(name: "bus", type: "String"),
        ]),
        "audio.master_volume" => Positron::CommandManifest.new(
          name: "audio.master_volume", args: [volume_arg]),
        "audio.pause_all"  => Positron::CommandManifest.new(name: "audio.pause_all"),
        "audio.resume_all" => Positron::CommandManifest.new(name: "audio.resume_all"),
        "audio.supported"  => Positron::CommandManifest.new(
          name: "audio.supported", returns: "Bool"),
        "audio.last_error" => Positron::CommandManifest.new(
          name: "audio.last_error", returns: "String?"),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      register(registry, "audio.play") do |args|
        Sysports::Audio.play(str(args, "path"),
          volume: float(args, "volume", 1.0f32),
          loop: bool(args, "loop", false))
      end

      register(registry, "audio.play_stream") do |args|
        sound = Sysports::Audio.play_stream(str(args, "path"),
          volume: float(args, "volume", 1.0f32),
          loop: bool(args, "loop", false),
          bus: args["bus"]?.try(&.as_s?))
        sound ? json_id(sound.id) : JSON.parse("null")
      end

      register(registry, "audio.stop") { |args| Sysports::Audio.stop(int(args, "id")); JSON.parse("{}") }
      register(registry, "audio.stop_all") { |_args| Sysports::Audio.stop_all; JSON.parse("{}") }

      register(registry, "audio.set_volume") do |args|
        sound_volume(int(args, "id"), float(args, "volume", 1.0f32))
      end

      register(registry, "audio.pause") { |args| sound_control(int(args, "id"), :pause) }
      register(registry, "audio.resume") { |args| sound_control(int(args, "id"), :resume) }

      register(registry, "audio.playing") { |args| playing_json(int(args, "id")) }

      register(registry, "audio.position") do |args|
        id = int(args, "id")
        JSON.parse({cursor: position(id)[:cursor], length: position(id)[:length]}.to_json)
      end

      register(registry, "audio.sample_load") do |args|
        sample = Sysports::Audio.sample(str(args, "path"))
        sample ? json_id(sample.id) : JSON.parse("null")
      end

      register(registry, "audio.sample_play") do |args|
        sound = play_sample(int(args, "id"),
          volume: float(args, "volume", 1.0f32),
          loop: bool(args, "loop", false),
          bus: args["bus"]?.try(&.as_s?))
        sound ? json_id(sound.id) : JSON.parse("null")
      end

      register(registry, "audio.sample_release") { |args| sample_release(int(args, "id")) }

      register(registry, "audio.bus_volume") do |args|
        Sysports::Audio.bus(str(args, "bus")).volume = float(args, "volume", 1.0f32)
        JSON.parse("{}")
      end

      register(registry, "audio.bus_pause") do |args|
        Sysports::Audio.bus(str(args, "bus")).paused = bool(args, "paused", true)
        JSON.parse("{}")
      end

      register(registry, "audio.bus_stop") do |args|
        Sysports::Audio.bus(str(args, "bus")).stop_all
        JSON.parse("{}")
      end

      register(registry, "audio.master_volume") do |args|
        Sysports::Audio.master_volume = float(args, "volume", 1.0f32)
        JSON.parse("{}")
      end

      register(registry, "audio.pause_all") { |_args| Sysports::Audio.pause_all; JSON.parse("{}") }
      register(registry, "audio.resume_all") { |_args| Sysports::Audio.resume_all; JSON.parse("{}") }
      register(registry, "audio.supported") { |_args| JSON.parse(Sysports::Audio.supported?.to_json) }
      register(registry, "audio.last_error") do |_args|
        err = Sysports::Audio.last_error
        err ? JSON.parse(err.to_json) : JSON.parse("null")
      end
    end

    def state : Hash(String, JSON::Any)
      {"supported" => JSON.parse(Sysports::Audio.supported?.to_json)}
    end

    # --- host-side handle API (app code, not the frontend) ---

    # Play a sound and return its Sysports handle for live control.
    def play_handle(path : String, volume : Float32 = 1.0f32,
                    loop : Bool = false, bus : String? = nil)
      Sysports::Audio.play_stream(path, volume: volume, loop: loop, bus: bus)
    end

    # A decoded sample handle (Sysports::Audio::Sample).
    def sample_handle(path : String)
      Sysports::Audio.sample(path)
    end

    # --- helpers ---

    private def sound_volume(id : Int32, volume : Float32)
      runner = Sysports::Audio.runner_for(id)
      runner.try(&.set_volume(id, volume))
      JSON.parse("{}")
    end

    private def sound_control(id : Int32, what : Symbol)
      runner = Sysports::Audio.runner_for(id)
      case what
      when :pause  then runner.try(&.pause(id))
      when :resume then runner.try(&.resume(id))
      end
      JSON.parse("{}")
    end

    private def playing_json(id : Int32) : JSON::Any
      runner = Sysports::Audio.runner_for(id)
      playing = runner.try(&.playing?(id)) || false
      JSON.parse(playing.to_json)
    end

    private def position(id : Int32)
      runner = Sysports::Audio.runner_for(id)
      {
        cursor: (runner.try(&.cursor(id)) || 0.0f32),
        length: (runner.try(&.length(id)) || 0.0f32),
      }
    end

    private def play_sample(sid : Int32, volume : Float32, loop : Bool, bus : String?)
      runner = Sysports::Audio.runner
      return nil unless runner
      id = runner.play_sample(sid, volume, loop, bus)
      id > 0 ? Sysports::Audio::Sound.new(id) : nil
    end

    private def sample_release(sid : Int32)
      Sysports::Audio.runner.try(&.release_sample(sid))
      JSON.parse("{}")
    end

    private def json_id(id : Int32) : JSON::Any
      JSON.parse({id: id}.to_json)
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

    private def str(args : JSON::Any, key : String) : String
      args[key]?.try(&.as_s?) || ""
    end

    private def int(args : JSON::Any, key : String) : Int32
      args[key]?.try(&.as_i?) || 0
    end

    private def float(args : JSON::Any, key : String, fallback : Float32) : Float32
      args[key]?.try { |v| v.as_f?.try(&.to_f32) || v.as_i?.try(&.to_f32) } || fallback
    end

    private def bool(args : JSON::Any, key : String, fallback : Bool) : Bool
      args[key]?.try(&.as_bool?) || fallback
    end
  end
end
