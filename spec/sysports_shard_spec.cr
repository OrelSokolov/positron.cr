# Smoke: the shared OS-integration shard resolves from the positron
# dependency tree and answers its headless defaults (the full port
# specs live in sysports/spec/).
require "spec"
require "sysports"

describe "sysports shard" do
  it "loads and answers defaults" do
    Sysports::Haptics.supported?.should be_false
    Sysports::Badge.supported?.should be_false
    Sysports::Share.supported?.should be_false
    Sysports::Motion.reduced?.should be_false
    Sysports::Network.wifi?.should be_false # Offline/Unknown, never Wifi
    Sysports::UserDirs.home.should_not be_empty
  end

  it "runner hooks install and reset" do
    counts = [] of Int32
    Sysports::Badge.use_runner { |count| counts << count }
    Sysports::Badge.set(2).should be_true
    Sysports::Badge.use_runner
    Sysports::Badge.set(2).should be_false
    counts.should eq([2])
  end
end
