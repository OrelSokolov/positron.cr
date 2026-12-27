# Share: the platform share sheet. Android raises the ACTION_SEND
# chooser, iOS presents UIActivityViewController — both live behind an
# installable runner (the host's bridges). Desktops have no share
# sheet: the documented "best effort" fallback (copy to clipboard)
# belongs to the embedding framework, which owns a clipboard — without
# a runner the port reports unsupported.
#
# Fire-and-forget, never blocks.

module Sysports
  module Share
    # Native runner installed by the embedding framework:
    # (subject, text) → handed to the OS sheet?
    @@runner : Proc(String, String, Bool)?

    def self.use_runner(&runner : String, String -> Bool) : Nil
      @@runner = runner
    end

    # Drop the installed runner (spec hygiene).
    def self.use_runner : Nil
      @@runner = nil
    end

    def self.supported? : Bool
      !!@@runner
    end

    # `subject` doubles as the share title where the platform shows
    # one (Android chooser subject, iOS leading line). False where no
    # sheet exists and no fallback runner was installed.
    def self.text(subject : String, text : String) : Bool
      runner = @@runner
      return false unless runner
      runner.call(subject, text)
    end
  end
end
