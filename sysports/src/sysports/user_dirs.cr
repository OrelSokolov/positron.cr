# UserDirs: where an app should persist its state — home plus the
# per-platform base dirs.
#
# Linux/BSD reads the XDG base directory spec straight from the
# environment (defaults ~/.config, ~/.local/share, ~/.cache) and goes
# through `xdg-user-dir` for `documents` &c. macOS uses the Library
# layout (~/Library/Application Support, ~/Library/Caches) and the
# fixed home subfolders. Windows uses %USERPROFILE% / %APPDATA%
# (roaming config) / %LOCALAPPDATA% (local data; cache is a "cache"
# subfolder — the Electron convention), and resolves known folders
# (Documents, Downloads, Pictures) through `SHGetKnownFolderPath`
# (shell32).
#
# Android/iOS have no PATH/XDG to read (app sandbox dirs come from the
# OS through framework-specific bridges): the embedding framework
# installs an `Implementation` override — every public method checks
# it first.

module Sysports
  module UserDirs
    # Platform override installed by the embedding framework (Android
    # Context dirs, iOS sandbox layout); nil = the desktop mapping.
    @@override : Implementation?

    def self.use(implementation : Implementation?) : Nil
      @@override = implementation
    end

    # The override in force (spec hygiene / introspection).
    def self.override : Implementation?
      @@override
    end

    # The user's home directory (fallback: the working directory).
    def self.home : String
      if (impl = @@override)
        return impl.home
      end
      {% if flag?(:win32) %}
        ENV["USERPROFILE"]? || Dir.current
      {% else %}
        ENV["HOME"]? || Dir.current
      {% end %}
    end

    # User-specific configuration: $XDG_CONFIG_HOME (default
    # ~/.config) on Linux/BSD; ~/Library/Application Support on macOS;
    # %APPDATA% (roaming) on Windows.
    def self.config : String
      if (impl = @@override)
        return impl.config
      end
      {% if flag?(:win32) %}
        ENV["APPDATA"]? || home
      {% elsif flag?(:darwin) %}
        File.join(home, "Library/Application Support")
      {% else %}
        xdg_path("XDG_CONFIG_HOME", ".config")
      {% end %}
    end

    # User-specific data: $XDG_DATA_HOME (default ~/.local/share) on
    # Linux/BSD; ~/Library/Application Support on macOS;
    # %LOCALAPPDATA% on Windows.
    def self.data : String
      if (impl = @@override)
        return impl.data
      end
      {% if flag?(:win32) %}
        ENV["LOCALAPPDATA"]? || config
      {% elsif flag?(:darwin) %}
        File.join(home, "Library/Application Support")
      {% else %}
        xdg_path("XDG_DATA_HOME", ".local/share")
      {% end %}
    end

    # User-specific non-essential cache: $XDG_CACHE_HOME (default
    # ~/.cache) on Linux/BSD; ~/Library/Caches on macOS;
    # %LOCALAPPDATA%\cache on Windows.
    def self.cache : String
      if (impl = @@override)
        return impl.cache
      end
      {% if flag?(:win32) %}
        File.join(data, "cache")
      {% elsif flag?(:darwin) %}
        File.join(home, "Library/Caches")
      {% else %}
        xdg_path("XDG_CACHE_HOME", ".cache")
      {% end %}
    end

    # A known/XDG user dir by its name ("DOCUMENTS", "DOWNLOADS",
    # "PICTURES", …), or nil when not available. Linux/BSD resolves
    # through `xdg-user-dir`; macOS maps to the fixed home subfolder
    # (only when it exists); Windows through `SHGetKnownFolderPath`
    # (cached). Android/iOS: the installed override.
    def self.user_dir(name : String) : String?
      if (impl = @@override)
        return impl.user_dir(name)
      end
      {% if flag?(:win32) %}
        guid = KNOWN_FOLDERS[name]?
        return nil unless guid
        @@known_cache[name] ||= known_folder(guid)
      {% elsif flag?(:darwin) %}
        folder = {"DESKTOP"   => "Desktop",
                  "DOCUMENTS" => "Documents",
                  "DOWNLOADS" => "Downloads",
                  "MUSIC"     => "Music",
                  "PICTURES"  => "Pictures",
                  "VIDEOS"    => "Movies"}[name]? || name
        dir = File.join(home, folder)
        Dir.exists?(dir) ? dir : nil
      {% else %}
        Tools.run("xdg-user-dir", [name])
      {% end %}
    end

    def self.documents : String?
      user_dir("DOCUMENTS")
    end

    def self.downloads : String?
      user_dir("DOWNLOADS")
    end

    def self.pictures : String?
      user_dir("PICTURES")
    end

    # Platform seam for sandboxes the shard cannot read (Android
    # Context dirs through the host's bridge, iOS layout).
    abstract class Implementation
      abstract def home : String
      abstract def config : String
      abstract def data : String
      abstract def cache : String
      abstract def user_dir(name : String) : String?
    end

    private def self.xdg_path(env_var : String, fallback : String) : String
      value = ENV[env_var]?
      return value if value && !value.empty?
      File.join(home, fallback)
    end

    {% if flag?(:win32) %}
      # Known-folder GUIDs for the `user_dir` names.
      KNOWN_FOLDERS = {
        "DOCUMENTS" => "FDD39AD0-238F-46AF-ADB4-6C85480369C7",
        "DOWNLOADS" => "374DE290-123F-4565-9164-39C4925E467B",
        "PICTURES"  => "33E28130-4E1E-4676-835A-98395C3BC3BB",
      }

      @@known_cache = {} of String => String?

      @[Link("shell32")]
      @[Link("ole32")]
      lib LibKnownFolder
        struct GUID
          data1 : UInt32
          data2 : UInt16
          data3 : UInt16
          data4 : UInt8[8]
        end

        fun SHGetKnownFolderPath(rfid : GUID*, flags : UInt32,
                                 token : Void*, ppsz_path : UInt16**) : Int32
        fun CoTaskMemFree(pv : Void*) : Nil
      end

      protected def self.known_folder(guid : String) : String?
        bytes = guid_bytes(guid)
        return nil unless bytes
        guid_ptr = Pointer(LibKnownFolder::GUID).malloc
        guid_ptr.to_unsafe.copy_from(bytes.to_unsafe, 16)
        out_path = Pointer(UInt16).null
        hr = LibKnownFolder.SHGetKnownFolderPath(guid_ptr, 0_u32,
          Pointer(Void).null, pointerof(out_path))
        return nil unless hr.zero? && !out_path.null?
        len = 0
        while out_path[len] != 0
          len += 1
        end
        result = String.from_utf16(Slice.new(out_path, len))
        LibKnownFolder.CoTaskMemFree(out_path.as(Void*))
        result
      rescue
        nil
      end

      # RFC-4122 GUID string ("FDD39AD0-238F-...") → 16 bytes in the
      # Windows GUID struct layout (first fields little-endian).
      protected def self.guid_bytes(guid : String) : Bytes?
        parts = guid.split('-')
        return nil unless parts.size == 5
        d1 = parts[0].to_u32?(16) # may exceed Int32 (e.g. FDD39AD0)
        d2 = parts[1].to_i32?(16)
        d3 = parts[2].to_i32?(16)
        rest = parts[3] + parts[4]
        return nil unless d1 && d2 && d3 && rest.size == 16
        tail = [] of UInt8
        8.times do |i|
          byte = rest[i*2, 2].to_i32?(16)
          return nil unless byte
          tail << byte.to_u8!
        end
        Bytes.new(16).tap do |b|
          b[0] = (d1 & 0xFF).to_u8!
          b[1] = ((d1 >> 8) & 0xFF).to_u8!
          b[2] = ((d1 >> 16) & 0xFF).to_u8!
          b[3] = ((d1 >> 24) & 0xFF).to_u8!
          b[4] = (d2 & 0xFF).to_u8!
          b[5] = ((d2 >> 8) & 0xFF).to_u8!
          b[6] = (d3 & 0xFF).to_u8!
          b[7] = ((d3 >> 8) & 0xFF).to_u8!
          8.times { |i| b[8 + i] = tail[i] }
        end
      end
    {% end %}
  end
end
