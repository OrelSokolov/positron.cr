module Positron::Plugins
  # Platform seam for the share plugin: the platform share sheet.
  abstract class ShareAdapter
    # Whether the platform has a share sheet.
    abstract def supported? : Bool

    # `subject` doubles as the share title where the platform shows
    # one (Android chooser subject, iOS leading line). Returns whether
    # the text was handed to the OS (fire-and-forget — the call never
    # waits for the user).
    abstract def share_text(subject : String, text : String) : Bool
  end
end
