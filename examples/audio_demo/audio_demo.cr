require "../../src/positron"
# The native audio engine is opt-in: this require links the vendored C
# (desktops/iOS) resp. wires the Java MediaPlayer/AudioRecord bridge
# (Android).
require "../../src/positron/plugins/audio/runner"
require "../../src/positron/plugins/audio/plugin"
require "../../src/positron/plugins/microphone/plugin"

class AudioDemoApp < Positron::Application
  embed_application_files(__DIR__, "../../assets/crystal-icon")

  def configure_plugins
    use Positron::Plugins::AudioPlugin
    use Positron::Plugins::Microphone
  end

  def register_commands(registry)
    command_registry
  end

  def on_ready
    write_beep

    webview.create(Positron::WebViewConfig.new(
      title: "Positron Audio Demo",
      width: 640,
      height: 520,
      icon: icon_source(:svg)
    ))

    webview.bind("crystal") do |json|
      host.dispatch(json)
    end

    webview.load_html(application_html)
  end

  # A small synthesized chime written to the user cache dir at boot —
  # no binary asset in the repo, and playback has a real file to play.
  # UserDirs.cache works everywhere: XDG cache on Linux, ~/Library/
  # Caches on macOS (the app container on iOS), and the Android host
  # installs the Context-dir override at boot.
  def beep_path : String
    File.join(Sysports::UserDirs.cache, "positron_audio_demo_beep.wav")
  end

  @[Positron::Command]
  def beep_path_command : String
    beep_path
  end

  # 0.8s two-tone chime, 44.1 kHz mono 16-bit PCM.
  private def write_beep : Nil
    path = beep_path
    return if File.exists?(path)

    rate = 44_100
    samples = [] of Int16
    total = (rate * 0.8).to_i
    total.times do |i|
      t = i.to_f32 / rate
      freq = i < total // 2 ? 660.0f32 : 880.0f32
      # A short attack/release envelope so it doesn't click.
      env = {t / 0.01f32, 1.0f32, (0.8f32 - t) / 0.05f32}.min.clamp(0.0f32, 1.0f32)
      value = (Math.sin(2 * Math::PI * freq * t) * 0.35f32 * env)
      samples << (value * Int16::MAX).to_i16
    end

    data = IO::Memory.new
    total.times { |i| data.write_bytes(samples[i], IO::ByteFormat::LittleEndian) }
    payload = data.to_slice
    File.open(path, "w") do |f|
      f.write(wav_header(payload.size, rate))
      f.write(payload)
    end
  end

  private def wav_header(data_size : Int32, rate : Int32) : Bytes
    header = IO::Memory.new
    header << "RIFF"
    header.write_bytes(36 + data_size, IO::ByteFormat::LittleEndian)
    header << "WAVEfmt "
    header.write_bytes(16, IO::ByteFormat::LittleEndian)   # fmt chunk size
    header.write_bytes(1_u16, IO::ByteFormat::LittleEndian)  # PCM
    header.write_bytes(1_u16, IO::ByteFormat::LittleEndian)  # mono
    header.write_bytes(rate, IO::ByteFormat::LittleEndian)
    header.write_bytes(rate * 2, IO::ByteFormat::LittleEndian) # byte rate
    header.write_bytes(2_u16, IO::ByteFormat::LittleEndian)    # block align
    header.write_bytes(16_u16, IO::ByteFormat::LittleEndian)   # bits
    header << "data"
    header.write_bytes(data_size, IO::ByteFormat::LittleEndian)
    header.to_slice
  end
end

{% if flag?(:android) %}
  # Mobile: the native shim owns the lifecycle; register the app for
  # the host thread boot (see src/positron/entry/android.cr).
  Positron::EntryAndroid.app(AudioDemoApp)
{% else %}
  AudioDemoApp.new.run
{% end %}
