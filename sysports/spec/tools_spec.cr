require "spec"
require "../src/sysports"

describe Sysports::Tools do
  it "which finds a POSIX tool" do
    {% if flag?(:win32) %}
      Sysports::Tools.which("cmd").should_not be_nil
    {% else %}
      Sysports::Tools.which("sh").should_not be_nil
    {% end %}
  end

  it "which returns nil for a missing tool" do
    Sysports::Tools.which("definitely-not-a-real-tool-xyz").should be_nil
  end

  it "run captures output of a successful tool" do
    out = Sysports::Tools.run("echo", ["hello"])
    out.should eq("hello")
  end

  it "run returns nil on non-zero exit" do
    Sysports::Tools.run("false", [] of String).should be_nil
  end

  it "run returns nil for a missing tool" do
    Sysports::Tools.run("definitely-not-a-real-tool-xyz",
      [] of String).should be_nil
  end

  it "run? reports the exit status" do
    Sysports::Tools.run?("true", [] of String).should be_true
    Sysports::Tools.run?("false", [] of String).should be_false
  end

  it "spawn reports whether the process launched" do
    Sysports::Tools.spawn("definitely-not-a-real-tool-xyz",
      [] of String).should be_false
  end
end
