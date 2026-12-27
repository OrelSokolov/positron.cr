module Positron::Plugins
  # What carries traffic right now ("offline", "wifi", "wired",
  # "other", "unknown").
  enum NetworkState
    Offline
    Wifi
    Wired
    Other
    Unknown

    def to_label : String
      to_s.downcase
    end
  end

  # Platform seam for the network plugin: the OS's connectivity
  # answer.
  abstract class NetworkAdapter
    # A synchronous poll — cheap, but not free: call it when a screen
    # needs it, not on a timer.
    abstract def state : NetworkState

    # The Wi-Fi radio hardware switch — on, not necessarily
    # associated; nil where the OS doesn't expose it safely.
    def wifi_enabled? : Bool?
      nil
    end
  end
end
