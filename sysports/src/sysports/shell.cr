# Shell: hand a URL or a file to the OS — "open in the default
# browser" (open_url), "show in the file manager" (reveal) and "open
# with the default application" (open_path — the double-click
# behavior).
#
# Windows calls `ShellExecuteW` (shell32) directly — the documented
# way to launch a URL or folder with the default handler. Linux/BSD
# shells out to `xdg-open`, macOS to `open` / `open -R`.
#
# Android/iOS resolve through framework bridges (ACTION_VIEW /
# UIApplication) the shard cannot reach: the host installs an
# `Override` and the calls route through it. The call blocks only for
# the launcher itself, not for the app it spawns.

module Sysports
  module Shell
    # Platform override installed by the embedding framework for the
    # surfaces the shard has no native path for (Android ACTION_VIEW,
    # iOS UIApplication). nil = desktop logic.
    @@override : Override?

    def self.use(override : Override?) : Nil
      @@override = override
    end

    def self.override : Override?
      @@override
    end

    # Open `url` (http/https) in the default browser. False when no
    # launcher is available or it refused the URL.
    def self.open_url(url : String) : Bool
      if (impl = @@override)
        return impl.open_url(url)
      end
      {% if flag?(:win32) %}
        ShellExecute.execute("open", url)
      {% elsif flag?(:darwin) %}
        return false unless Tools.which("open")
        Tools.run?("open", [url])
      {% else %}
        return false unless Tools.which("xdg-open")
        Tools.run?("xdg-open", [url])
      {% end %}
    end

    # Reveal `path` (file or directory) in the system file manager.
    def self.reveal(path : String) : Bool
      if (impl = @@override)
        return impl.reveal(path)
      end
      {% if flag?(:win32) %}
        # `explorer /select,<path>` opens the folder AND highlights the
        # item (parity with macOS `open -R`). Explorer exits immediately
        # with a meaningless code — only the spawn counts.
        return false unless Tools.which("explorer")
        Tools.spawn("explorer", ["/select,#{File.expand_path(path)}"])
      {% elsif flag?(:darwin) %}
        return false unless Tools.which("open")
        Tools.run?("open", ["-R", File.expand_path(path)])
      {% else %}
        return false unless Tools.which("xdg-open")
        Tools.run?("xdg-open", [File.dirname(File.expand_path(path))])
      {% end %}
    end

    # Open `path` (file or directory) with its default OS application —
    # what a double click does. False when no launcher is available or
    # it refused the path.
    def self.open_path(path : String) : Bool
      path = File.expand_path(path)
      if (impl = @@override)
        return impl.open_path(path)
      end
      {% if flag?(:win32) %}
        ShellExecute.execute("open", path)
      {% elsif flag?(:darwin) %}
        return false unless Tools.which("open")
        Tools.run?("open", [path])
      {% else %}
        return false unless Tools.which("xdg-open")
        Tools.run?("xdg-open", [path])
      {% end %}
    end

    # Platform seam for the mobile bridges.
    abstract class Override
      abstract def open_url(url : String) : Bool
      abstract def reveal(path : String) : Bool
      abstract def open_path(path : String) : Bool
    end

    # Win32 launcher shared by the flavors.
    module ShellExecute
      {% if flag?(:win32) %}
        SW_SHOWNORMAL = 1

        @[Link("shell32")]
        lib LibShellExecute
          # hwnd, verb, file, params, dir, show → HINSTANCE (> 32 = OK).
          fun ShellExecuteW(hwnd : Void*, verb : UInt16*, file : UInt16*,
                            params : UInt16*, dir : UInt16*, show_cmd : Int32) : Void*
        end

        # `ShellExecuteW` returns an HINSTANCE cast; values ≤ 32 are
        # error codes, anything above means the handler launched.
        def self.execute(verb : String, target : String) : Bool
          result = LibShellExecute.ShellExecuteW(
            nil, verb.to_utf16, target.to_utf16,
            Pointer(UInt16).null, Pointer(UInt16).null, SW_SHOWNORMAL)
          result.address > 32
        end
      {% end %}
    end
  end
end
