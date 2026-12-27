require "spec"
require "../src/sysports"

# A fake runner covering the whole Audio::Runner surface — records
# calls, answers from a scriptable table.
private class FakeAudioRunner
  include Sysports::Audio::Runner

  property plays = [] of {path: String, volume: Float32, loop: Bool, stream: Bool, bus: String?}
  property stopped = [] of Int32
  property stopped_all = false
  property volumes = {} of Int32 => Float32
  property bus_volumes = {} of String => Float32
  property master : Float32? = nil
  property next_id : Int32 = 1
  property refuse = false

  def play(path : String, volume : Float32, loop : Bool) : Int32
    play(path, volume, loop, false, nil)
  end

  def play(path : String, volume : Float32, loop : Bool,
           stream : Bool, bus : String?) : Int32
    @plays << {path: path, volume: volume, loop: loop,
               stream: stream, bus: bus}
    return 0 if @refuse
    id = @next_id
    @next_id += 1
    id
  end

  def stop(id : Int32) : Nil
    @stopped << id
  end

  def stop_all : Nil
    @stopped_all = true
  end

  def set_volume(id : Int32, volume : Float32) : Nil
    @volumes[id] = volume
  end

  def bus_volume(name : String, volume : Float32) : Nil
    @bus_volumes[name] = volume
  end

  def master_volume(volume : Float32) : Nil
    @master = volume
  end
end

private class TinyRunner
  include Sysports::Audio::Runner

  def play(path : String, volume : Float32, loop : Bool) : Int32
    0
  end

  def stop(id : Int32) : Nil
  end

  def stop_all : Nil
  end
end

private class AcceptingV1Runner
  include Sysports::Audio::Runner

  def play(path : String, volume : Float32, loop : Bool) : Int32
    1
  end

  def stop(id : Int32) : Nil
  end

  def stop_all : Nil
  end
end

describe Sysports::Audio do
  after_each do
    Sysports::Audio.use
    Sysports::Audio.last_error = nil
  end

  it "is an honest no-op without a runner" do
    Sysports::Audio.supported?.should be_false
    Sysports::Audio.play("click.wav").should be_false
    Sysports::Audio.play_stream("music.ogg").should be_nil
    Sysports::Audio.sample("click.wav").should be_nil
    Sysports::Audio.sample(Bytes.new(4)).should be_nil
    Sysports::Audio.stop(1)
    Sysports::Audio.stop_all
    Sysports::Audio.master_volume = 0.5f32
    Sysports::Audio.bus("sfx").volume = 0.5f32
    Sysports::Audio.last_error.should be_nil
  end

  it "routes play through the runner" do
    fake = FakeAudioRunner.new
    Sysports::Audio.use(fake)

    Sysports::Audio.supported?.should be_true
    Sysports::Audio.play("click.wav", volume: 0.8f32, loop: true).should be_true
    fake.plays.should eq([{path: "click.wav", volume: 0.8f32,
                           loop: true, stream: false, bus: nil}])

    sound = Sysports::Audio.play_stream("music.ogg", loop: true, bus: "music")
    sound.should_not be_nil
    fake.plays.last[:stream].should be_true
    fake.plays.last[:bus].should eq("music")
    sound.not_nil!.stop
    fake.stopped.should contain(sound.not_nil!.id)
  end

  it "a refused play reports false" do
    fake = FakeAudioRunner.new
    fake.refuse = true
    Sysports::Audio.use(fake)
    Sysports::Audio.play("nope.wav").should be_false
    Sysports::Audio.play_stream("nope.wav").should be_nil
  end

  it "bus and master volume ride the runner" do
    fake = FakeAudioRunner.new
    Sysports::Audio.use(fake)

    Sysports::Audio.bus("sfx").volume = 0.25f32
    fake.bus_volumes["sfx"].should eq(0.25f32)
    Sysports::Audio.bus("sfx").stop_all
    Sysports::Audio.master_volume = 0.5f32
    fake.master.should eq(0.5f32)
  end

  it "sound handles control volume through the runner" do
    fake = FakeAudioRunner.new
    Sysports::Audio.use(fake)
    sound = Sysports::Audio.play_stream("a.wav").not_nil!
    sound.volume = 0.3f32
    fake.volumes[sound.id].should eq(0.3f32)
  end

  it "partial runners keep compiling (v1 trio only)" do
    runner = TinyRunner.new
    Sysports::Audio.use(runner)
    # v2 surface degrades to unsupported instead of raising: a v1-only
    # runner that refuses (id 0) answers nil / false everywhere.
    Sysports::Audio.sample("x.wav").should be_nil
    Sysports::Audio.play_stream("y.wav").should be_nil
    Sysports::Audio.play("y.wav").should be_false
    # And one that accepts plays through the v2 default:
    accepting = AcceptingV1Runner.new
    Sysports::Audio.use(accepting)
    sound = Sysports::Audio.play_stream("y.wav")
    sound.should_not be_nil
    sound.not_nil!.playing?.should be_false # default: unsupported
  end

  it "alarm_stream lane toggles" do
    Sysports::Audio.alarm_stream?.should be_false
    Sysports::Audio.alarm_stream = true
    Sysports::Audio.alarm_stream?.should be_true
    Sysports::Audio.alarm_stream = false
  end
end

private class FakeMicRunner
  include Sysports::Microphone::Runner

  property opened = [] of {rate: Int32, ch: Int32, ring: Int32}
  property closed = [] of Int32
  property frames_in_ring = 0u64

  def open(sample_rate : Int32, channels : Int32, ring_frames : Int32) : Int32
    @opened << {rate: sample_rate, ch: channels, ring: ring_frames}
    7
  end

  def read(id : Int32, buf : Bytes) : Int32
    frames = {buf.size // 4, 3}.min
    frames
  end

  def available_frames(id : Int32) : UInt64
    @frames_in_ring
  end

  def close(id : Int32) : Nil
    @closed << id
  end
end

describe Sysports::Microphone do
  after_each do
    Sysports::Microphone.use
    Sysports::Microphone.last_error = nil
  end

  it "open returns nil without a runner" do
    Sysports::Microphone.supported?.should be_false
    Sysports::Microphone.open.should be_nil
    Sysports::Microphone.last_error.should be_nil
  end

  it "open routes the request through the runner" do
    Sysports::Microphone.use(FakeMicRunner.new)
    mic = Sysports::Microphone.open(sample_rate: 16_000, channels: 2)
    mic.should_not be_nil
    mic.not_nil!.channels.should eq(2)

    buf = Bytes.new(4 * 16)
    mic.not_nil!.read(buf).should eq(3)
    mic.not_nil!.close
    # After close the handle is dead: reads answer 0, no runner calls.
    mic.not_nil!.read(buf).should eq(0)
  end

  it "available_frames reports the ring state" do
    fake = FakeMicRunner.new
    Sysports::Microphone.use(fake)
    fake.frames_in_ring = 100u64
    mic = Sysports::Microphone.open.not_nil!
    mic.available_frames.should eq(100)
    mic.close
  end

  it "a runner refusing open surfaces as nil" do
    Sysports::Microphone.use(RefusingMicRunner.new)
    Sysports::Microphone.open.should be_nil
  end
end

private class RefusingMicRunner
  include Sysports::Microphone::Runner

  def open(sample_rate : Int32, channels : Int32, ring_frames : Int32) : Int32
    0
  end
end
