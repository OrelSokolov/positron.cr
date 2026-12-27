require "sysports"
require "./adapter"

module Positron::Plugins
  # Desktop shell adapter: everything (xdg-open / open / open -R /
  # ShellExecuteW) lives in the shared sysports shard — one place for
  # every framework.
  class DesktopShellAdapter < ShellAdapter
    def open_url(url : String) : Bool
      Sysports::Shell.open_url(url)
    end

    def reveal(path : String) : Bool
      Sysports::Shell.reveal(path)
    end

    def open_path(path : String) : Bool
      Sysports::Shell.open_path(path)
    end
  end
end
