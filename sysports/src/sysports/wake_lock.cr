# WakeLock: keep the display from sleeping while the app is in a
# "watching" state (video playback, a timer running).
#
# acquire is idempotent (one slot — a second acquire while held keeps
# the existing assertion); release is safe when not held. macOS holds
# an IOPMAssertion (IOKit/CoreFoundation C API, no ObjC needed),
# Windows arms SetThreadExecutionState, Linux/BSD has no portable
# single call: the port tries the org.freedesktop.ScreenSaver D-Bus
# inhibition through gdbus when present and reports false otherwise.
# Android/iOS go through the host's bridge — installable runner.

module Sysports
  module WakeLock
    # Bridge runner installed by the embedding framework for platforms
    # the shard has no native path for (Android FLAG_KEEP_SCREEN_ON,
    # iOS idle timer). nil = native path.
    @@runner : {acquire: Proc(String, Bool), release: Proc(Nil)}?

    # Linux D-Bus inhibition cookie (nil = none held), set by the
    # gdbus fallback path.
    @@dbus_cookie : String?

    # macOS IOPMAssertion id (0 = none held).
    @@assertion_id : UInt32?

    # Windows: whether SetThreadExecutionState was armed.
    @@win_armed : Bool?

    def self.use_runner(acquire : Proc(String, Bool),
                        release : Proc(Nil)) : Nil
      @@runner = {acquire: acquire, release: release}
    end

    # Drop the installed runner (spec hygiene).
    def self.use_runner : Nil
      @@runner = nil
    end

    # Ask the OS to keep the display awake. `reason` shows up in
    # pmset assertions / power reports. Returns false when the
    # platform refuses (or has no mechanism at all).
    def self.acquire(reason : String = "app in use") : Bool
      if (runner = @@runner)
        return runner[:acquire].call(reason)
      end
      {% if flag?(:darwin) && !flag?(:ios) %}
        pm_acquire(reason)
      {% elsif flag?(:win32) %}
        es_acquire
      {% elsif flag?(:linux) && !flag?(:android) %}
        dbus_acquire(reason)
      {% else %}
        false
      {% end %}
    end

    # Let the display sleep again. Always safe to call.
    def self.release : Nil
      if (runner = @@runner)
        runner[:release].call
        return
      end
      {% if flag?(:darwin) && !flag?(:ios) %}
        pm_release
      {% elsif flag?(:win32) %}
        es_release
      {% elsif flag?(:linux) && !flag?(:android) %}
        dbus_release
      {% end %}
    end

    # True while a wake lock is held on this port's bookkeeping.
    def self.held? : Bool
      return true if @@runner
      {% if flag?(:darwin) && !flag?(:ios) %}
        !!@@assertion_id
      {% elsif flag?(:win32) %}
        !!@@win_armed
      {% else %}
        !!@@dbus_cookie
      {% end %}
    end

    # ---- macOS: IOPMAssertion (IOKit / CoreFoundation C API) -----------
    {% if flag?(:darwin) && !flag?(:ios) %}
      # kIOPMAssertionLevelOn
      KIOPMASSERTION_LEVEL_ON = 255_u32
      # kCFStringEncodingUTF8
      KCF_STRING_ENCODING_UTF8 = 0x08000100_u32

      @[Link(framework: "CoreFoundation")]
      lib LibCFPM
        fun CFStringCreateWithCString(alloc : Void*, c_str : UInt8*,
                                      encoding : UInt32) : Void*
        fun CFRelease(cf : Void*) : Nil
      end

      @[Link(framework: "IOKit")]
      lib LibPM
        # IOReturn IOPMAssertionCreateWithName(CFStringRef type, level,
        #   CFStringRef name, IOPMAssertionID *id); kIOReturnSuccess == 0.
        fun IOPMAssertionCreateWithName(assertion_type : Void*, level : UInt32,
                                        assertion_name : Void*, assertion_id : UInt32*) : Int32
        fun IOPMAssertionRelease(assertion_id : UInt32) : Int32
      end

      private def self.pm_acquire(reason : String) : Bool
        cf_type = LibCFPM.CFStringCreateWithCString(nil,
          "PreventUserIdleDisplaySleep", KCF_STRING_ENCODING_UTF8)
        cf_name = LibCFPM.CFStringCreateWithCString(nil,
          reason.to_unsafe, KCF_STRING_ENCODING_UTF8)
        return false if cf_type.null? || cf_name.null?
        id = 0_u32
        rc = LibPM.IOPMAssertionCreateWithName(cf_type,
          KIOPMASSERTION_LEVEL_ON, cf_name, pointerof(id))
        LibCFPM.CFRelease(cf_type)
        LibCFPM.CFRelease(cf_name)
        return false unless rc.zero? && id != 0
        @@assertion_id = id
        true
      end

      private def self.pm_release : Nil
        id = @@assertion_id
        return unless id
        @@assertion_id = nil
        LibPM.IOPMAssertionRelease(id)
      end
    {% end %}

    # ---- Windows: SetThreadExecutionState --------------------------------
    {% if flag?(:win32) %}
      ES_CONTINUOUS       = 0x8000_0000_u32
      ES_DISPLAY_REQUIRED = 0x0000_0002_u32

      @[Link("kernel32")]
      lib LibES
        fun SetThreadExecutionState(es_flags : UInt32) : UInt32
      end

      private def self.es_acquire : Bool
        rc = LibES.SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED)
        @@win_armed = rc != 0
        rc != 0
      end

      private def self.es_release : Nil
        return unless @@win_armed
        @@win_armed = false
        LibES.SetThreadExecutionState(ES_CONTINUOUS)
      end
    {% end %}

    # ---- Linux fallback ---------------------------------------------------

    # Session-bus ScreenSaver inhibition; works on GNOME/KDE session
    # daemons. The cookie string comes back from the D-Bus reply.
    {% if flag?(:linux) && !flag?(:android) %}
      private def self.dbus_acquire(reason : String) : Bool
        reply = Tools.run("gdbus", [
          "call", "--session",
          "--dest", "org.freedesktop.ScreenSaver",
          "--object-path", "/org/freedesktop/ScreenSaver",
          "--method", "org.freedesktop.ScreenSaver.Inhibit",
          "app", reason,
        ])
        return false unless reply
        # Reply: (uint32 N,) — keep the whole string as the cookie;
        # UnInhibit takes the number back out of it.
        @@dbus_cookie = reply
        true
      end

      private def self.dbus_release : Nil
        cookie = @@dbus_cookie
        return unless cookie
        @@dbus_cookie = nil
        number = cookie.scan(/\d+/).first?.try(&.[0]) || ""
        Tools.spawn("gdbus", [
          "call", "--session",
          "--dest", "org.freedesktop.ScreenSaver",
          "--object-path", "/org/freedesktop/ScreenSaver",
          "--method", "org.freedesktop.ScreenSaver.UnInhibit",
          number,
        ])
      end
    {% end %}
  end
end
