require "spec"
require "../src/sysports"

describe Sysports::Network do
  after_each do
    Sysports::Network.use(nil)
  end

  it "routes through the installed bridge" do
    Sysports::Network.use(-> { Sysports::Network::State::Wifi })
    Sysports::Network.state.should eq(Sysports::Network::State::Wifi)
    Sysports::Network.wifi?.should be_true
    Sysports::Network.online?.should be_true
  end

  it "offline is not online" do
    Sysports::Network.use(-> { Sysports::Network::State::Offline })
    Sysports::Network.online?.should be_false
    Sysports::Network.wifi?.should be_false
  end

  it "wired/other count as online but not wifi" do
    Sysports::Network.use(-> { Sysports::Network::State::Wired })
    Sysports::Network.online?.should be_true
    Sysports::Network.wifi?.should be_false
    Sysports::Network.use(-> { Sysports::Network::State::Other })
    Sysports::Network.online?.should be_true
  end

  it "native desktop walk answers a real enum value" do
    Sysports::Network.use(nil)
    {% if flag?(:win32) || (!(flag?(:android) || flag?(:ios) || flag?(:win32))) %}
      # A real getifaddrs/GetAdaptersAddresses walk: on a connected
      # dev machine never Offline, on a hermetic CI container possibly
      # Offline — either way a defined State, never a crash.
      [Sysports::Network::State::Offline, Sysports::Network::State::Wifi,
       Sysports::Network::State::Wired, Sysports::Network::State::Other,
       Sysports::Network::State::Unknown].should contain(Sysports::Network.state)
    {% else %}
      Sysports::Network.state.should eq(Sysports::Network::State::Unknown)
    {% end %}
  end
end
