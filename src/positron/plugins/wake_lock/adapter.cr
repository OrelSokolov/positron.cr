module Positron::Plugins
  # Platform seam for the wake_lock plugin: keep the display awake
  # while the app is in a "watching" state.
  abstract class WakeLockAdapter
    # Ask the OS to keep the display awake. `reason` shows up in
    # pmset assertions / power reports. Idempotent while held.
    abstract def acquire(reason : String) : Bool

    # Let the display sleep again. Always safe to call.
    abstract def release : Nil

    # True while a wake lock is held on the adapter's bookkeeping.
    abstract def held? : Bool
  end
end
