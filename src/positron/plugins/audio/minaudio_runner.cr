# The native audio runner over the minaudio shard (OrelSokolov/
# minaudio.cr, vendored miniaudio C): macOS/Windows/Linux desktops and
# iOS (build_ios.sh compiles the per-target object and links it).
# Opt-in — `require "positron/plugins/audio/runner"` — apps without it
# keep the headless no-op ports and link no audio code (the same
# opt-in shape egui.cr's `egui/driver/audio` uses).
#
# Android routes to ./android_runner.cr instead: playback through the
# Java MediaPlayer pool, capture through AudioRecord — both bridge
# methods on PositronBridge, no C in the APK (the vendor quirks
# miniaudio fights on Android — silent AAudio streams, background
# device teardown — don't exist for MediaPlayer).
#
# macOS microphone caveat: a bare dev binary inherits the terminal's
# TCC identity — open the mic from a bundled .app (usage key in
# Info.plist, cf. the camera plugin) or the OS may refuse/abort.

require "minaudio"
require "sysports"
require "log"

module Positron
  module Plugins
    module Audio
      Log = ::Log.for("positron.plugins.audio")

      # One shared engine: opening a playback device per sound would
      # exhaust the device quickly. Lazy: the engine opens the default
      # device on first play. After a failed open the refusal is
      # remembered for a short cooldown and Audio.play returns false
      # until then — retrying the device on every call would thrash,
      # but a permanent latch would disable audio for the whole session
      # over one bad moment (the device can refuse while the app is
      # backgrounded and work again seconds later).
      #
      # A live engine can also lose its DEVICE while running (route
      # change / vendor background manager): plays through it fail
      # forever unless the engine is torn down. play_locked recycles
      # on the first such error and retries on a fresh engine, so
      # recovery happens in the same play, not after a restart.
      class MinAudioRunner
        include Sysports::Audio::Runner

        @engine : MinAudio::Engine?
        @failed_at : Time::Instant? = nil
        @sounds = {} of Int32 => MinAudio::Sound
        # sound id → the sample it plays through (release_sample stops
        # dependents before freeing the buffer's memory).
        @sample_of = {} of Int32 => Int32
        @samples = {} of Int32 => MinAudio::AudioBuffer
        @groups = {} of String => MinAudio::SoundGroup
        @next_id = 1
        @next_sample_id = 1
        @lock = Thread::Mutex.new

        private def open_engine : MinAudio::Engine?
          begin
            eng = MinAudio::Engine.new
            Sysports::Audio.last_error = nil
            eng
          rescue ex : MinAudio::Error
            Sysports::Audio.last_error = "engine: #{ex.message}"
            Log.error { "engine init failed: #{ex.message}" }
            nil
          end
        end

        # Cooldown after a failed engine init — Audio.play keeps
        # refusing (reason in last_error) until it elapses, then the
        # next play retries the device.
        FAILED_RETRY_COOLDOWN = 2.seconds

        private def engine : MinAudio::Engine?
          return nil if failed_recently?
          @engine ||= begin
            eng = open_engine
            @failed_at = Time.instant unless eng
            eng
          end
        end

        private def failed_recently? : Bool
          (at = @failed_at) ? Time.instant < at + FAILED_RETRY_COOLDOWN : false
        end

        # Dead-engine recycling: an engine whose device died out from
        # under it stays broken forever, and since @engine is non-nil,
        # open_engine never runs again. Every play goes via play_locked:
        # a MinAudio::Error tears the engine down (sounds/groups die
        # with it) and the second attempt opens a fresh one — the same
        # moment usually opens fine.
        private def recycle_engine : Nil
          if (eng = @engine)
            @engine = nil
            @groups.clear
            begin
              eng.stop_all
            rescue ex : MinAudio::Error
            end
            begin
              eng.close
            rescue ex : MinAudio::Error
            end
          end
        end

        # Runner surface (Sysports::Audio.reset_device): drop the
        # engine and the failure cooldown — the next play opens a
        # fresh device even when the previous open failed moments ago.
        def reset_device : Nil
          @lock.synchronize do
            @failed_at = nil
            recycle_engine
          end
        end

        # The locked play core (callers hold @lock): up to two attempts
        # — the current engine, then (after an error-triggered recycle)
        # a fresh one. Returns the sound id (0 = refused; reason in
        # Sysports::Audio.last_error).
        private def play_locked(sample_id : Int32 = 0,
                                &make_sound : MinAudio::Engine -> MinAudio::Sound) : Int32
          2.times do |attempt|
            unless (eng = engine)
              Sysports::Audio.last_error ||= "engine unavailable"
              return 0
            end
            begin
              sound = make_sound.call(eng)
              id = register(sound, sample_id)
              Sysports::Audio.last_error = nil
              return id
            rescue ex : MinAudio::Error
              Sysports::Audio.last_error = ex.message.to_s
              Log.warn { "play attempt #{attempt} failed (#{ex.message}) — recycling engine" }
              recycle_engine
            end
          end
          0
        end

        # The named bus, created on first use (nil = the master group).
        private def group_for(name : String?) : MinAudio::SoundGroup?
          return nil unless name
          eng = engine
          return nil unless eng
          @groups[name] ||= eng.group
        end

        # Register a started sound under a fresh id (locked by
        # callers).
        private def register(sound : MinAudio::Sound,
                             sample_id : Int32 = 0) : Int32
          id = @next_id
          @next_id += 1
          @sounds[id] = sound
          @sample_of[id] = sample_id if sample_id > 0
          # Reap finished one-shots so long sessions don't accumulate.
          reap_locked
          id
        end

        private def reap_locked : Nil
          # Hash#reject! returns self (the SURVIVORS) — collecting the
          # doomed entries first is the only correct shape here. Close
          # them explicitly (deterministic ma_sound_uninit instead of
          # GC finalizers); Sound#close is idempotent.
          doomed = @sounds.select { |_, s| s.closed? || (!s.looping? && s.at_end?) }
          return if doomed.empty?
          doomed.each_key do |sid|
            @sounds.delete(sid)
            @sample_of.delete(sid)
          end
          doomed.each_value(&.close)
        end

        def play(path : String, volume : Float32, loop : Bool) : Int32
          play(path, volume, loop, false, nil)
        end

        def play(path : String, volume : Float32, loop : Bool,
                 stream : Bool, bus : String?) : Int32
          @lock.synchronize do
            play_locked do |eng|
              eng.play(path, volume: volume, loop: loop,
                stream: stream, group: group_for(bus))
            end
          end
        end

        # Samples decode headless (ma_decoder only) — no playback
        # device is opened until something actually plays, so sample
        # loading works on machines without an output device too.
        def load_sample(path : String) : Int32
          @lock.synchronize do
            register_sample(MinAudio::AudioBuffer.from_file(path))
          end
        rescue ex : MinAudio::Error
          Sysports::Audio.last_error = ex.message.to_s
          Log.warn { "load_sample #{path.inspect} failed: #{ex.message}" }
          0
        end

        def load_sample_bytes(data : Bytes) : Int32
          @lock.synchronize do
            register_sample(MinAudio::AudioBuffer.from_memory(data))
          end
        rescue ex : MinAudio::Error
          Sysports::Audio.last_error = ex.message.to_s
          Log.warn { "load_sample(bytes) failed: #{ex.message}" }
          0
        end

        def play_sample(sid : Int32, volume : Float32, loop : Bool,
                        bus : String?) : Int32
          @lock.synchronize do
            buffer = @samples[sid]?
            unless buffer
              Sysports::Audio.last_error ||= "unknown sample id #{sid}"
              return 0
            end
            play_locked(sid) do |eng|
              sound = eng.sound(buffer, group: group_for(bus))
              sound.looping = true if loop
              sound.volume = volume unless volume == 1.0f32
              sound.start
              sound
            end
          end
        end

        def release_sample(sid : Int32) : Nil
          @lock.synchronize do
            buffer = @samples.delete(sid)
            next unless buffer
            # Stop and uninit every voice playing through the buffer
            # before freeing its memory (a live Sound reading freed PCM
            # would crash the audio thread). Collect first — mutating a
            # Hash inside #each is undefined in Crystal.
            doomed = @sample_of.select { |_, sample_id| sample_id == sid }
            doomed.each_key do |sound_id|
              if (s = @sounds.delete(sound_id))
                s.stop rescue nil
                s.close
              end
              @sample_of.delete(sound_id)
            end
            buffer.close
          end
        end

        def set_volume(id : Int32, volume : Float32) : Nil
          @lock.synchronize { @sounds[id]?.try(&.volume = volume) }
        end

        # ma_sound_stop keeps the cursor — start replays from it, i.e.
        # this is a real pause, not a reset.
        def pause(id : Int32) : Nil
          @lock.synchronize { @sounds[id]?.try { |s| s.stop rescue nil } }
        end

        def resume(id : Int32) : Nil
          @lock.synchronize { @sounds[id]?.try { |s| s.start rescue nil } }
        end

        def stop(id : Int32) : Nil
          @lock.synchronize do
            if (s = @sounds.delete(id))
              s.stop rescue nil
              s.close
            end
            @sample_of.delete(id)
          end
        end

        # The natural poll point for fire-and-forget sounds — reaping
        # here keeps @sounds bounded even when nothing new is played
        # for a long time.
        def playing?(id : Int32) : Bool
          @lock.synchronize do
            reap_locked
            @sounds[id]?.try(&.playing?) || false
          end
        end

        def cursor(id : Int32) : Float32
          @lock.synchronize { @sounds[id]?.try(&.cursor) || 0.0f32 }
        end

        def length(id : Int32) : Float32
          @lock.synchronize { @sounds[id]?.try(&.length) || 0.0f32 }
        end

        def bus_volume(name : String, volume : Float32) : Nil
          @lock.synchronize { group_for(name).try(&.volume = volume) }
        end

        def bus_paused(name : String, paused : Bool) : Nil
          @lock.synchronize do
            group_for(name).try { |g| paused ? g.stop : g.start }
          end
        end

        def bus_stop(name : String) : Nil
          @lock.synchronize { group_for(name).try(&.stop) }
        end

        def master_volume(volume : Float32) : Nil
          @lock.synchronize { engine.try(&.volume = volume) }
        end

        def pause_all : Nil
          @lock.synchronize { engine.try(&.pause) }
        end

        def resume_all : Nil
          @lock.synchronize { engine.try(&.resume) }
        end

        def stop_all : Nil
          @lock.synchronize do
            @sounds.each_value do |s|
              s.stop rescue nil
              s.close
            end
            @sounds.clear
            @sample_of.clear
          end
        end

        private def register_sample(buffer : MinAudio::AudioBuffer) : Int32
          sid = @next_sample_id
          @next_sample_id += 1
          @samples[sid] = buffer
          Sysports::Audio.last_error = nil
          sid
        end
      end

      # Microphone runner over MinAudio::Capture (ma_device + C ring:
      # the audio-thread callback never enters Crystal). Pull model —
      # read() never blocks.
      #
      # macOS TCC: a bare dev binary inherits the terminal's identity —
      # the OS mic prompt never shows for the app itself; run from a
      # bundled .app (see the file comment above). A refusal surfaces
      # as nil + Microphone.last_error, never a crash.
      class MicRunner
        include Sysports::Microphone::Runner

        Log = ::Log.for("positron.plugins.microphone")

        @captures = {} of Int32 => MinAudio::Capture
        @next_id = 1
        @lock = Thread::Mutex.new

        def open(sample_rate : Int32, channels : Int32,
                 ring_frames : Int32) : Int32
          cap = MinAudio::Capture.new(sample_rate: sample_rate,
            channels: channels, ring_frames: ring_frames)
          cap.start
          @lock.synchronize do
            id = @next_id
            @next_id += 1
            @captures[id] = cap
            Sysports::Microphone.last_error = nil
            id
          end
        rescue ex : MinAudio::Error
          Sysports::Microphone.last_error = ex.message.to_s
          Log.warn { "mic open failed: #{ex.message}" }
          0
        end

        def read(id : Int32, buf : Bytes) : Int32
          @lock.synchronize { @captures[id]?.try(&.read(buf)) } || 0
        end

        def available_frames(id : Int32) : UInt64
          @lock.synchronize { @captures[id]?.try(&.available_frames) } || 0u64
        end

        def start(id : Int32) : Nil
          @lock.synchronize { @captures[id]?.try { |c| c.start rescue nil } }
        end

        def stop(id : Int32) : Nil
          @lock.synchronize { @captures[id]?.try { |c| c.stop rescue nil } }
        end

        def close(id : Int32) : Nil
          cap = @lock.synchronize { @captures.delete(id) }
          return unless cap
          cap.stop rescue nil
          cap.close
        end
      end

      # Installed at require time — the opt-in this file IS.
      Sysports::Audio.use(MinAudioRunner.new)
      Sysports::Microphone.use(MicRunner.new)
    end
  end
end
