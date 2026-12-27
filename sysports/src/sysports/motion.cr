# Motion: the OS accessibility motion setting — the Crystal-side
# equivalent of CSS `prefers-reduced-motion`. When it reports true,
# the host tells the frontend (a class on the root element, a state
# slice) so animations collapse to zero duration — the accessibility
# rule.
#
# The core stays headless: the default implementation answers false;
# the embedding framework installs the platform reader (macOS:
# NSWorkspace's accessibilityDisplayShouldReduceMotion through its
# ObjC layer). The host polls it (its own cadence) and syncs the
# frontend, so a mid-run OS toggle takes effect without an app
# restart.

module Sysports
  module Motion
    @@default = Implementation.new
    @@implementation : Implementation?

    # Install a platform implementation (called by the embedding
    # framework); nil restores the headless default (spec hygiene).
    def self.use(implementation : Implementation?) : Nil
      @@implementation = implementation
    end

    # The implementation in force (the headless default when nothing
    # is installed).
    def self.implementation : Implementation
      @@implementation || @@default
    end

    # True when the OS asks for reduced motion.
    def self.reduced? : Bool
      implementation.reduced?
    end

    # Platform seam; the default is a headless no-op.
    class Implementation
      def reduced? : Bool
        false
      end
    end
  end
end
