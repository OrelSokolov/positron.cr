require "spec"
require "../src/sysports"

describe Sysports::WakeLock do
  after_each do
    Sysports::WakeLock.use_runner
  end

  it "routes through the installed runner" do
    acquired = false
    released = false
    Sysports::WakeLock.use_runner(
      ->(reason : String) { acquired = true; reason.should eq("playing"); true },
      -> { released = true })
    # egui parity: an installed runner slot counts as held (the
    # backend owns the assertion, acquire/release ride through it).
    Sysports::WakeLock.held?.should be_true
    Sysports::WakeLock.acquire("playing").should be_true
    acquired.should be_true
    Sysports::WakeLock.release
    released.should be_true
    Sysports::WakeLock.held?.should be_true
  end

  it "runner refusal propagates" do
    Sysports::WakeLock.use_runner(
      ->(_reason : String) { false },
      -> { })
    Sysports::WakeLock.acquire("why").should be_false
  end

  it "release without acquire is safe" do
    Sysports::WakeLock.use_runner
    Sysports::WakeLock.release
    Sysports::WakeLock.held?.should be_false
  end

  it "native desktop path acquires and releases" do
    Sysports::WakeLock.use_runner
    # macOS IOPMAssertion / Windows SetThreadExecutionState / Linux
    # D-Bus (false on headless CI without a session bus): whatever
    # acquire answers, release must be safe and the bookkeeping must
    # follow it.
    ok = Sysports::WakeLock.acquire("sysports spec")
    Sysports::WakeLock.held?.should eq(ok)
    Sysports::WakeLock.release
    Sysports::WakeLock.held?.should be_false
  end
end
