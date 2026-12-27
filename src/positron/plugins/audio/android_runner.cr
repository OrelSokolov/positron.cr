# The Android audio runner: playback through the Java MediaPlayer
# pool, capture through AudioRecord — all bridge methods on
# PositronBridge (android/src/com/positron/shim/PositronActivity.java),
# so the APK links no audio C. Nothing of miniaudio/AAudio/OpenSL in
# the playback path — the vendor quirks miniaudio fights on Android
# (silent AAudio streams on some OEM builds, background device
# teardown) don't exist for MediaPlayer: per-sound players need no
# device recovery at all (a finished or errored player releases
# itself; the next play makes a fresh one).
#
# The full Runner surface maps like this:
# - play/play_sample → pool id (0 = refused, Audio.last_error pulled
#   from the Java side); MediaPlayer decodes in chunks — every play
#   streams, whether the caller asked for it or not.
# - samples: MediaPlayer has no in-memory reuse, so load_sample just
#   records the path and play_sample starts a fresh player per voice —
#   honest overlaid replays, slightly heavier than shared voices.
# - volume math stays in Crystal: effective = base × bus × master,
#   pushed down as an int percent (the bridge takes no float args).
# - buses: Crystal-side name → live ids map; pause/stop walk it.
# - reset_device: nothing to recover — players are per-sound and
#   self-releasing; the next play is always a fresh instance.
#
# Microphone: AudioRecord on its own Java thread into a bounded f32
# ring (drops the oldest samples when the consumer reads slower than
# the mic delivers); micRead returns a base64 chunk (little-endian f32
# interleaved), the runner decodes into the caller's buffer. The
# RECORD_AUDIO runtime permission is requested through the existing
# permissions bridge before the first open (a pending request
# surfaces as "try again" in last_error).

require "base64"
require "log"
require "sysports"
require "../../adapters/android/shim"
require "../../adapters/android/jni"

module Positron
  module Plugins
    module Audio
      Log = ::Log.for("positron.plugins.audio")

      class JavaAudioRunner
        include Sysports::Audio::Runner

        # Per-id playback record: the Crystal-side volume bookkeeping.
        private record Play, volume : Float32, bus : String?, looping : Bool

        # A loaded sample: the source path (decoded by MediaPlayer per
        # voice).
        private record SampleRec, path : String

        @sounds = {} of Int32 => Play
        @samples = {} of Int32 => SampleRec
        @buses = {} of String => Float32
        @master = 1.0f32
        @next_sample_id = 1
        @lock = Thread::Mutex.new

        private def bridge : Positron::Adapters::Android::LibJNI::JObject
          Positron::Adapters::Android::LibShim.positron_shim_bridge
        end

        private def jni
          Positron::Adapters::Android::JNI.instance
        end

        # The last Java-side refusal, into the port's diagnosable
        # last_error.
        private def pull_error : Nil
          err = jni.call_string(bridge, "audioLastError", "()Ljava/lang/String;")
          Sysports::Audio.last_error = err.try(&.empty?) ? nil : err
        end

        # The effective volume pushed to the player: base × bus ×
        # master, as an int percent (the bridge takes no floats).
        private def push_volume(id : Int32, play : Play) : Nil
          bus_v = play.bus.try { |b| @buses[b]? } || 1.0f32
          pct = (play.volume * bus_v * @master * 100.0f32).round.clamp(0.0f32, 100.0f32).to_i
          jni.call_void(bridge, "audioSetVolume", "(II)V", [id.to_i64, pct.to_i64])
        end

        private def play_locked(path : String, volume : Float32,
                                loop : Bool, bus : String?) : Int32
          id = jni.call_int(bridge, "audioPlay",
            "(Ljava/lang/String;ZI)I",
            [jni.to_java(path).address.to_i64, loop ? 1_i64 : 0_i64, 100_i64])
          if id > 0
            play = Play.new(volume, bus, loop)
            @sounds[id] = play
            push_volume(id, play)
            Sysports::Audio.last_error = nil
          else
            pull_error
            Log.warn { "java play refused: #{Sysports::Audio.last_error}" }
          end
          id
        end

        def play(path : String, volume : Float32, loop : Bool) : Int32
          play(path, volume, loop, true, nil)
        end

        def play(path : String, volume : Float32, loop : Bool,
                 stream : Bool, bus : String?) : Int32
          # MediaPlayer decodes in chunks — every play streams, whether
          # the caller asked for it or not (no up-front decode spike).
          @lock.synchronize { play_locked(path, volume, loop, bus) }
        end

        def load_sample(path : String) : Int32
          @lock.synchronize do
            unless File.exists?(path)
              Sysports::Audio.last_error = "file not found: #{path}"
              return 0
            end
            sid = @next_sample_id
            @next_sample_id += 1
            @samples[sid] = SampleRec.new(path)
            Sysports::Audio.last_error = nil
            sid
          end
        end

        def load_sample_bytes(data : Bytes) : Int32
          # MediaPlayer eats only sources, not raw memory — the bytes
          # go through a temp file.
          @lock.synchronize do
            begin
              tf = File.tempfile("positron_audio", ".bin")
              tf.write(data)
              tf.flush
              tf.close
              sid = @next_sample_id
              @next_sample_id += 1
              @samples[sid] = SampleRec.new(tf.path)
              Sysports::Audio.last_error = nil
              sid
            rescue ex : IO::Error | File::Error
              Sysports::Audio.last_error = "temp file: #{ex.message}"
              0
            end
          end
        end

        def play_sample(sid : Int32, volume : Float32, loop : Bool,
                        bus : String?) : Int32
          @lock.synchronize do
            sample = @samples[sid]?
            unless sample
              Sysports::Audio.last_error ||= "unknown sample id #{sid}"
              return 0
            end
            play_locked(sample.path, volume, loop, bus)
          end
        end

        def release_sample(sid : Int32) : Nil
          @lock.synchronize { @samples.delete(sid) }
        end

        def set_volume(id : Int32, volume : Float32) : Nil
          @lock.synchronize do
            if (play = @sounds[id]?)
              play = Play.new(volume, play.bus, play.looping)
              @sounds[id] = play
              push_volume(id, play)
            end
          end
        end

        def pause(id : Int32) : Nil
          @lock.synchronize { jni.call_void(bridge, "audioPause", "(I)V", [id.to_i64]) }
        end

        def resume(id : Int32) : Nil
          @lock.synchronize { jni.call_void(bridge, "audioResume", "(I)V", [id.to_i64]) }
        end

        def stop(id : Int32) : Nil
          @lock.synchronize do
            jni.call_void(bridge, "audioStop", "(I)V", [id.to_i64])
            @sounds.delete(id)
          end
        end

        # In-flight semantics: true while the player lives in the pool
        # and isn't paused — including the async-prepare window, so
        # `play → playing?` holds from the first frame.
        def playing?(id : Int32) : Bool
          jni.call_int(bridge, "audioPlaying", "(I)I", [id.to_i64]) == 1
        end

        def cursor(id : Int32) : Float32
          ms = jni.call_int(bridge, "audioCursor", "(I)I", [id.to_i64])
          ms > 0 ? ms / 1000.0f32 : 0.0f32
        end

        def length(id : Int32) : Float32
          ms = jni.call_int(bridge, "audioLength", "(I)I", [id.to_i64])
          ms > 0 ? ms / 1000.0f32 : 0.0f32
        end

        def bus_volume(name : String, volume : Float32) : Nil
          @lock.synchronize do
            @buses[name] = volume
            @sounds.each do |id, play|
              push_volume(id, play) if play.bus == name
            end
          end
        end

        def bus_paused(name : String, paused : Bool) : Nil
          @lock.synchronize do
            @sounds.each do |id, play|
              if play.bus == name
                method = paused ? "audioPause" : "audioResume"
                jni.call_void(bridge, method, "(I)V", [id.to_i64])
              end
            end
          end
        end

        def bus_stop(name : String) : Nil
          @lock.synchronize do
            # Collect first — mutating a Hash inside #each is undefined
            # in Crystal.
            doomed = @sounds.select { |_, play| play.bus == name }
            doomed.each_key do |id|
              jni.call_void(bridge, "audioStop", "(I)V", [id.to_i64])
              @sounds.delete(id)
            end
          end
        end

        def master_volume(volume : Float32) : Nil
          @lock.synchronize do
            @master = volume
            @sounds.each { |id, play| push_volume(id, play) }
          end
        end

        def pause_all : Nil
          @lock.synchronize do
            @sounds.each_key { |id| jni.call_void(bridge, "audioPause", "(I)V", [id.to_i64]) }
          end
        end

        def resume_all : Nil
          @lock.synchronize do
            @sounds.each_key { |id| jni.call_void(bridge, "audioResume", "(I)V", [id.to_i64]) }
          end
        end

        def stop_all : Nil
          @lock.synchronize do
            jni.call_void(bridge, "audioStopAll", "()V")
            @sounds.clear
          end
        end

        # Nothing to recover: no shared device exists — per-sound
        # players release themselves and every play builds a fresh
        # instance.
        def reset_device : Nil
        end
      end

      # AudioRecord on a Java thread into a bounded f32 ring; micRead
      # returns base64 f32 chunks. The RECORD_AUDIO gate rides the
      # existing permissions bridge (checkOsPermission /
      # requestOsPermission — UI-thread marshalling on the Java side).
      class JavaMicRunner
        include Sysports::Microphone::Runner

        Log = ::Log.for("positron.plugins.microphone")

        @mics = {} of Int32 => {rate: Int32, ch: Int32}
        @lock = Thread::Mutex.new

        private def bridge : Positron::Adapters::Android::LibJNI::JObject
          Positron::Adapters::Android::LibShim.positron_shim_bridge
        end

        private def jni
          Positron::Adapters::Android::JNI.instance
        end

        # The RECORD_AUDIO runtime permission: "granted" → open,
        # "prompt" → fire the OS dialog and answer "try again" (the
        # next open, after the user answers, succeeds), "denied" →
        # refused for good.
        private def permission_ok? : Bool
          state = jni.call_string(bridge, "checkOsPermission",
            "(Ljava/lang/String;)Ljava/lang/String;",
            [jni.to_java("microphone").address.to_i64]) || "denied"
          case state
          when "granted"
            true
          when "prompt"
            jni.call_bool(bridge, "requestOsPermission",
              "(Ljava/lang/String;)Z",
              [jni.to_java("microphone").address.to_i64])
            Sysports::Microphone.last_error =
              "microphone permission requested — allow it and try again"
            false
          else
            Sysports::Microphone.last_error =
              "microphone denied (system settings → Permissions)"
            false
          end
        end

        def open(sample_rate : Int32, channels : Int32,
                 ring_frames : Int32) : Int32
          return 0 unless permission_ok?
          id = jni.call_int(bridge, "micOpen", "(III)I",
            [sample_rate.to_i64, channels.to_i64, ring_frames.to_i64])
          if id > 0
            @mics[id] = {rate: sample_rate, ch: channels}
            Sysports::Microphone.last_error = nil
          else
            err = jni.call_string(bridge, "micLastError", "()Ljava/lang/String;")
            Sysports::Microphone.last_error = err.try(&.empty?) ? "mic open refused" : err
          end
          id
        end

        def read(id : Int32, buf : Bytes) : Int32
          info = @mics[id]?
          return 0 unless info
          channels = {info[:ch], 1}.max
          max_frames = buf.size // (channels * 4)
          return 0 if max_frames <= 0
          chunk = jni.call_string(bridge, "micRead", "(II)Ljava/lang/String;",
            [id.to_i64, max_frames.to_i64])
          return 0 unless chunk && !chunk.empty?
          bytes = Base64.decode(chunk)
          frames = bytes.size // (channels * 4)
          return 0 if frames <= 0
          copy = {frames * channels * 4, buf.size}.min
          buf.copy_from(bytes.to_unsafe, copy)
          frames
        rescue ex
          Log.error(exception: ex) { "mic read failed" }
          0
        end

        def available_frames(id : Int32) : UInt64
          frames = jni.call_int(bridge, "micAvailable", "(I)I", [id.to_i64])
          frames > 0 ? frames.to_u64 : 0u64
        end

        def start(id : Int32) : Nil
          jni.call_void(bridge, "micStart", "(I)V", [id.to_i64])
        end

        def stop(id : Int32) : Nil
          jni.call_void(bridge, "micStop", "(I)V", [id.to_i64])
        end

        def close(id : Int32) : Nil
          @mics.delete(id)
          jni.call_void(bridge, "micClose", "(I)V", [id.to_i64])
        end
      end

      # Installed at require time — the opt-in this file IS (reached
      # through runner.cr's android branch).
      Sysports::Audio.use(JavaAudioRunner.new)
      Sysports::Microphone.use(JavaMicRunner.new)
    end
  end
end
