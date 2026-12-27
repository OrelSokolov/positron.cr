require "sysports"
require "./adapter"

module Positron::Plugins
  # Desktop wake_lock adapter: the sysports shard owns the native
  # surface (macOS IOPMAssertion, Windows SetThreadExecutionState,
  # Linux org.freedesktop.ScreenSaver D-Bus inhibition).
  class DesktopWakeLockAdapter < WakeLockAdapter
    def acquire(reason : String) : Bool
      Sysports::WakeLock.acquire(reason)
    end

    def release : Nil
      Sysports::WakeLock.release
    end

    def held? : Bool
      Sysports::WakeLock.held?
    end
  end
end
