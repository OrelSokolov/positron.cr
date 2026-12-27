require "../src/positron"
require "../src/positron/plugins/audio/plugin"
require "../src/positron/plugins/microphone/plugin"
require "spec"
require "json"
require "base64"

# The audio/microphone plugins (opt-in like sqlite — NOT required by
# src/positron.cr, so requiring the plugin files here links no C):
# headless specs against fake Sysports runners. The native minaudio
# runner itself is covered by the audio_demo example (real playback).

def dispatch_command(plugin : Positron::Plugin, name : String, args = {} of String => JSON::Any)
  registry = Positron::CommandRegistry.new
  state = Positron::StateManager.new
  plugin.bind(registry, state)
  request = Positron::CommandRequest.new(
    id: "spec", name: name, args: JSON.parse(args.to_json))
  registry.dispatch(request)
end

# --- audio plugin -----------------------------------------------------------

private class ScriptedAudioRunner
  include Sysports::Audio::Runner

  property plays = [] of {path: String, volume: Float32, loop: Bool, stream: Bool, bus: String?}
  property stops = [] of Int32
  property volumes = {} of Int32 => Float32
  property paused = [] of Int32
  property resumed = [] of Int32
  property playing_ids = [] of Int32
  property bus_volumes = {} of String => Float32
  property bus_paused = {} of String => Bool
  property bus_stops = [] of String
  property master : Float32? = nil
  property paused_all = false
  property resumed_all = false
  property stopped_all = false
  @next_id = 1

  def play(path : String, volume : Float32, loop : Bool) : Int32
    play(path, volume, loop, false, nil)
  end

  def play(path : String, volume : Float32, loop : Bool,
           stream : Bool, bus : String?) : Int32
    @plays << {path: path, volume: volume, loop: loop,
               stream: stream, bus: bus}
    id = @next_id
    @next_id += 1
    id
  end

  def stop(id : Int32) : Nil
    @stops << id
  end

  def stop_all : Nil
    @stopped_all = true
  end

  def set_volume(id : Int32, volume : Float32) : Nil
    @volumes[id] = volume
  end

  def pause(id : Int32) : Nil
    @paused << id
  end

  def resume(id : Int32) : Nil
    @resumed << id
  end

  def playing?(id : Int32) : Bool
    @playing_ids.includes?(id)
  end

  def cursor(id : Int32) : Float32
    1.5f32
  end

  def length(id : Int32) : Float32
    3.0f32
  end

  def bus_volume(name : String, volume : Float32) : Nil
    @bus_volumes[name] = volume
  end

  def bus_paused(name : String, paused : Bool) : Nil
    @bus_paused[name] = paused
  end

  def bus_stop(name : String) : Nil
    @bus_stops << name
  end

  def master_volume(volume : Float32) : Nil
    @master = volume
  end

  def pause_all : Nil
    @paused_all = true
  end

  def resume_all : Nil
    @resumed_all = true
  end
end

describe Positron::Plugins::AudioPlugin do
  after_each do
    Sysports::Audio.use
    Sysports::Audio.last_error = nil
  end

  it "is an honest no-op without a runner" do
    plugin = Positron::Plugins::AudioPlugin.new

    dispatch_command(plugin, "audio.play", {"path" => "x.wav"})
      .data.as_bool.should be_false
    dispatch_command(plugin, "audio.play_stream", {"path" => "x.wav"})
      .data.raw.should be_nil
    dispatch_command(plugin, "audio.supported").data.as_bool.should be_false
    dispatch_command(plugin, "audio.last_error").data.raw.should be_nil
    # No crash on control commands:
    dispatch_command(plugin, "audio.stop", {"id" => 1}).success.should be_true
    dispatch_command(plugin, "audio.stop_all").success.should be_true
  end

  it "routes play/play_stream through the runner" do
    fake = ScriptedAudioRunner.new
    Sysports::Audio.use(fake)
    plugin = Positron::Plugins::AudioPlugin.new

    ok = dispatch_command(plugin, "audio.play",
      {"path" => "click.wav", "volume" => 0.5, "loop" => true})
    ok.data.as_bool.should be_true
    fake.plays.should eq([{path: "click.wav", volume: 0.5f32,
                           loop: true, stream: false, bus: nil}])

    stream = dispatch_command(plugin, "audio.play_stream",
      {"path" => "music.ogg", "bus" => "music", "loop" => true})
    stream.data["id"].as_i.should be > 0
    fake.plays.last[:stream].should be_true
    fake.plays.last[:bus].should eq("music")
  end

  it "controls a playing sound" do
    fake = ScriptedAudioRunner.new
    fake.playing_ids << 1
    Sysports::Audio.use(fake)
    plugin = Positron::Plugins::AudioPlugin.new

    dispatch_command(plugin, "audio.play", {"path" => "a.wav"})
    id = fake.plays.size # ids start at 1

    dispatch_command(plugin, "audio.set_volume", {"id" => 1, "volume" => 0.25})
    fake.volumes[1]?.should eq(0.25f32)

    dispatch_command(plugin, "audio.pause", {"id" => 1})
    fake.paused.should contain(1)
    dispatch_command(plugin, "audio.resume", {"id" => 1})
    fake.resumed.should contain(1)
    dispatch_command(plugin, "audio.playing", {"id" => 1}).data.as_bool.should be_true
    dispatch_command(plugin, "audio.stop", {"id" => 1})
    fake.stops.should contain(1)

    pos = dispatch_command(plugin, "audio.position", {"id" => 1})
    pos.data["cursor"].as_f.should eq(1.5)
    pos.data["length"].as_f.should eq(3.0)
  end

  it "buses and master ride the runner" do
    fake = ScriptedAudioRunner.new
    Sysports::Audio.use(fake)
    plugin = Positron::Plugins::AudioPlugin.new

    dispatch_command(plugin, "audio.bus_volume", {"bus" => "sfx", "volume" => 0.5})
    fake.bus_volumes["sfx"].should eq(0.5f32)
    dispatch_command(plugin, "audio.bus_pause", {"bus" => "sfx", "paused" => true})
    fake.bus_paused["sfx"].should be_true
    dispatch_command(plugin, "audio.bus_stop", {"bus" => "sfx"})
    fake.bus_stops.should contain("sfx")
    dispatch_command(plugin, "audio.master_volume", {"volume" => 0.8})
    fake.master.should eq(0.8f32)
    dispatch_command(plugin, "audio.pause_all")
    fake.paused_all.should be_true
    dispatch_command(plugin, "audio.resume_all")
    fake.resumed_all.should be_true
    dispatch_command(plugin, "audio.stop_all")
    fake.stopped_all.should be_true
  end

  it "exposes the manifest for the JS facade" do
    plugin = Positron::Plugins::AudioPlugin.new
    plugin.manifest.keys.should contain("audio.play")
    plugin.manifest.keys.should contain("audio.sample_load")
    plugin.supports?(:desktop).should be_true
    plugin.state["supported"].as_bool.should be_false
  end
end

# --- microphone plugin ------------------------------------------------------

private class ScriptedMicRunner
  include Sysports::Microphone::Runner

  property opened = [] of {rate: Int32, ch: Int32, ring: Int32}
  property closed = [] of Int32
  property started = [] of Int32
  property stopped = [] of Int32
  property pending_frames = 0u64
  @next_id = 1

  def open(sample_rate : Int32, channels : Int32, ring_frames : Int32) : Int32
    @opened << {rate: sample_rate, ch: channels, ring: ring_frames}
    id = @next_id
    @next_id += 1
    id
  end

  def read(id : Int32, buf : Bytes) : Int32
    frames = {buf.size // 4, @pending_frames.to_i}.min
    @pending_frames -= frames if frames > 0
    frames
  end

  def available_frames(id : Int32) : UInt64
    @pending_frames
  end

  def start(id : Int32) : Nil
    @started << id
  end

  def stop(id : Int32) : Nil
    @stopped << id
  end

  def close(id : Int32) : Nil
    @closed << id
  end
end

describe Positron::Plugins::Microphone do
  after_each do
    Sysports::Microphone.use
    Sysports::Microphone.last_error = nil
  end

  it "open answers null without a runner" do
    plugin = Positron::Plugins::Microphone.new
    dispatch_command(plugin, "microphone.open").data.raw.should be_nil
    dispatch_command(plugin, "microphone.supported").data.as_bool.should be_false
  end

  it "open routes the request and read pulls base64 PCM" do
    fake = ScriptedMicRunner.new
    fake.pending_frames = 100u64
    Sysports::Microphone.use(fake)
    plugin = Positron::Plugins::Microphone.new

    opened = dispatch_command(plugin, "microphone.open",
      {"sampleRate" => 16_000, "channels" => 1})
    opened.data["id"].as_i.should eq(1)
    opened.data["sampleRate"].as_i.should eq(16_000)
    fake.opened.should eq([{rate: 16_000, ch: 1, ring: 16_384}])

    available = dispatch_command(plugin, "microphone.available", {"id" => 1})
    available.data["frames"].as_i.should eq(100)

    # The read burst is capped at 4800 frames; a mono read of 100
    # frames returns 400 bytes of (zero) PCM as base64.
    read = dispatch_command(plugin, "microphone.read", {"id" => 1})
    read.data["frames"].as_i.should eq(100)
    decoded = Base64.decode_string(read.data["data"].as_s)
    decoded.bytesize.should eq(100 * 1 * 4)
  end

  it "stop/start/close control the session" do
    fake = ScriptedMicRunner.new
    Sysports::Microphone.use(fake)
    plugin = Positron::Plugins::Microphone.new

    dispatch_command(plugin, "microphone.open")
    dispatch_command(plugin, "microphone.stop", {"id" => 1})
    fake.stopped.should contain(1)
    dispatch_command(plugin, "microphone.start", {"id" => 1})
    fake.started.should contain(1)
    dispatch_command(plugin, "microphone.close", {"id" => 1})
    fake.closed.should contain(1)
    # Dead handle: reads answer empty, no runner calls.
    read = dispatch_command(plugin, "microphone.read", {"id" => 1})
    read.data["frames"].as_i.should eq(0)
  end
end
