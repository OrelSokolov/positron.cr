# Subprocess helpers shared by the ports (`xdg-open`, `xdg-user-dir`,
# `gdbus`, `open`). Plain Process.run — the embedding framework's
# scheduler owns the waits. Everything here is fail-soft.

module Sysports
  module Tools
    EXEC_BITS = File::Permissions::OwnerExecute |
                File::Permissions::GroupExecute |
                File::Permissions::OtherExecute

    # First entry on PATH named `name` that is executable, or nil.
    def self.which(name : String) : String?
      {% if flag?(:win32) %}
        # No execute bits on Windows: existence of name+PATHEXT in a
        # PATH directory is the "executable" test.
        exts = ENV["PATHEXT"]?.try(&.split(';')) || [".exe", ".bat", ".cmd"]
        ENV["PATH"]?.try &.split(';').each do |dir|
          next if dir.empty?
          exts.each do |ext|
            return name if File.file?(File.join(dir, "#{name}#{ext}"))
          end
        end
      {% else %}
        ENV["PATH"]?.try &.split(':').each do |dir|
          next if dir.empty?
          path = File.join(dir, name)
          return name if executable?(path)
        end
      {% end %}
    end

    # Run a tool; nil unless it exited 0 with output.
    def self.run(name : String, args : Array(String)) : String?
      output = IO::Memory.new
      status = Process.run(name, args, output: output, error: IO::Memory.new)
      return nil unless status.success?
      result = output.to_s.strip
      result.empty? ? nil : result
    rescue
      nil
    end

    # Run a tool and report only whether it exited 0.
    def self.run?(name : String, args : Array(String)) : Bool
      Process.run(name, args, output: IO::Memory.new, error: IO::Memory.new).success?
    rescue
      false
    end

    # Fire-and-forget process: launch without waiting and report only
    # whether it started. For launchers whose exit code means nothing
    # (explorer) and for work that must not block the caller.
    def self.spawn(name : String, args : Array(String)) : Bool
      Process.new(name, args, output: Process::Redirect::Close,
        error: Process::Redirect::Close)
      true
    rescue
      false
    end

    {% unless flag?(:win32) %}
      private def self.executable?(path : String) : Bool
        info = File.info?(path)
        !info.nil? && !(info.not_nil!.permissions & EXEC_BITS).to_i.zero?
      end
    {% end %}
  end
end
