require "./adapter"

module Positron::Plugins
  # Desktop share adapter: no share sheet exists — the documented
  # "best effort" fallback (egui.cr's desktop contract) is copying the
  # text to the clipboard so the user can paste it anywhere. The
  # clipboard belongs to the clipboard plugin, so the proc is handed
  # in (`Share#on_ready` wires it from the host's plugin registry);
  # without one the call reports false.
  class DesktopShareAdapter < ShareAdapter
    property clipboard : Proc(String, Bool)? = nil

    def supported? : Bool
      true
    end

    def share_text(subject : String, text : String) : Bool
      clip = @clipboard
      return false unless clip
      clip.call("#{subject}\n\n#{text}")
    end
  end
end
