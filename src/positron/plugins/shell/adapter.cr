module Positron::Plugins
  # Platform seam for the shell plugin: hand a URL or a file to the OS.
  abstract class ShellAdapter
    # Open a URL (http/https) in the default browser. False when no
    # launcher is available or it refused the URL.
    abstract def open_url(url : String) : Bool

    # Reveal a file (or directory) in the system file manager.
    abstract def reveal(path : String) : Bool

    # Open a file with its default OS application (the double-click
    # behavior).
    abstract def open_path(path : String) : Bool
  end
end
