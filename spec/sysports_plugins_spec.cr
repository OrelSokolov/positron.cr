require "../src/positron"
require "spec"
require "json"

# The sysports parity surface (shell / wake_lock / network / badge /
# haptics / share): headless specs against fake adapters, following
# the dispatch_command pattern of plugins_spec.cr. The desktop
# adapters themselves are covered by the sysports shard's own spec
# suite (sysports/spec/).

def dispatch_command(plugin : Positron::Plugin, name : String, args = {} of String => JSON::Any)
  registry = Positron::CommandRegistry.new
  state = Positron::StateManager.new
  plugin.bind(registry, state)
  request = Positron::CommandRequest.new(
    id: "spec", name: name, args: JSON.parse(args.to_json))
  registry.dispatch(request)
end

# --- shell -----------------------------------------------------------------

private class FakeShellAdapter < Positron::Plugins::ShellAdapter
  property open_calls = [] of String
  property reveal_calls = [] of String
  property result = true

  def open_url(url : String) : Bool
    @open_calls << url
    @result
  end

  def reveal(path : String) : Bool
    @reveal_calls << path
    @result
  end

  def open_path(path : String) : Bool
    @result
  end
end

private class FakeShellPlugin < Positron::Plugins::Shell
  def initialize(@fake : FakeShellAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::Shell do
  it "routes open_url through the adapter" do
    fake = FakeShellAdapter.new
    plugin = FakeShellPlugin.new(fake)

    result = dispatch_command(plugin, "shell.open_url", {"url" => "https://example.com"})
    result.success.should be_true
    result.data.as_bool.should be_true
    fake.open_calls.should eq(["https://example.com"])
  end

  it "reports the adapter's refusal as data, not error" do
    fake = FakeShellAdapter.new
    fake.result = false
    plugin = FakeShellPlugin.new(fake)

    result = dispatch_command(plugin, "shell.reveal", {"path" => "/tmp"})
    result.success.should be_true
    result.data.as_bool.should be_false
    fake.reveal_calls.should eq(["/tmp"])
  end

  it "exposes the manifest for the JS facade" do
    plugin = Positron::Plugins::Shell.new
    plugin.manifest.keys.should contain("shell.open_url")
    plugin.manifest.keys.should contain("shell.reveal")
    plugin.manifest.keys.should contain("shell.open_path")
    plugin.supports?(:desktop).should be_true
  end
end

# --- wake_lock --------------------------------------------------------------

private class FakeWakeLockAdapter < Positron::Plugins::WakeLockAdapter
  property acquired = false
  property reasons = [] of String

  def acquire(reason : String) : Bool
    @reasons << reason
    @acquired = true
    true
  end

  def release : Nil
    @acquired = false
  end

  def held? : Bool
    @acquired
  end
end

private class FakeWakeLockPlugin < Positron::Plugins::WakeLock
  def initialize(@fake : FakeWakeLockAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::WakeLock do
  it "acquires, tracks and releases" do
    fake = FakeWakeLockAdapter.new
    plugin = FakeWakeLockPlugin.new(fake)
    fake.acquired.should be_false

    acquired = dispatch_command(plugin, "wake_lock.acquire", {"reason" => "playing video"})
    acquired.data.as_bool.should be_true
    fake.reasons.should eq(["playing video"])

    held = dispatch_command(plugin, "wake_lock.held")
    held.data.as_bool.should be_true

    dispatch_command(plugin, "wake_lock.release")
    dispatch_command(plugin, "wake_lock.held").data.as_bool.should be_false
  end

  it "falls back to the default reason" do
    fake = FakeWakeLockAdapter.new
    plugin = FakeWakeLockPlugin.new(fake)

    dispatch_command(plugin, "wake_lock.acquire")
    fake.reasons.should eq(["app in use"])
  end

  it "carries the held state slice" do
    fake = FakeWakeLockAdapter.new
    plugin = FakeWakeLockPlugin.new(fake)
    plugin.state["held"].as_bool.should be_false
    fake.acquire("x")
    plugin.state["held"].as_bool.should be_true
  end
end

# --- network ----------------------------------------------------------------

private class FakeNetworkAdapter < Positron::Plugins::NetworkAdapter
  property state_value : Positron::Plugins::NetworkState = Positron::Plugins::NetworkState::Offline

  def state : Positron::Plugins::NetworkState
    @state_value
  end

  def wifi_enabled? : Bool?
    nil
  end
end

private class FakeNetworkPlugin < Positron::Plugins::Network
  def initialize(@fake : FakeNetworkAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::Network do
  it "reports the state label and the online flag" do
    fake = FakeNetworkAdapter.new
    plugin = FakeNetworkPlugin.new(fake)

    fake.state_value = Positron::Plugins::NetworkState::Wifi
    result = dispatch_command(plugin, "network.state")
    result.data.as_s.should eq("wifi")
    dispatch_command(plugin, "network.online").data.as_bool.should be_true

    fake.state_value = Positron::Plugins::NetworkState::Offline
    dispatch_command(plugin, "network.state").data.as_s.should eq("offline")
    dispatch_command(plugin, "network.online").data.as_bool.should be_false

    fake.state_value = Positron::Plugins::NetworkState::Wired
    dispatch_command(plugin, "network.online").data.as_bool.should be_true
  end

  it "answers null for the radio switch where unknown" do
    plugin = FakeNetworkPlugin.new(FakeNetworkAdapter.new)
    result = dispatch_command(plugin, "network.wifi_enabled")
    result.data.as_s?.should be_nil
  end
end

# --- badge ------------------------------------------------------------------

private class FakeBadgeAdapter < Positron::Plugins::BadgeAdapter
  property counts = [] of Int32
  property available = true

  def supported? : Bool
    @available
  end

  def set(count : Int32) : Bool
    return false unless @available
    @counts << count
    true
  end
end

private class FakeBadgePlugin < Positron::Plugins::Badge
  def initialize(@fake : FakeBadgeAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::Badge do
  it "sets and clears through the adapter" do
    fake = FakeBadgeAdapter.new
    plugin = FakeBadgePlugin.new(fake)

    dispatch_command(plugin, "badge.set", {"count" => 7}).data.as_bool.should be_true
    dispatch_command(plugin, "badge.clear")
    fake.counts.should eq([7, 0])
  end

  it "answers supported and carries it in the state slice" do
    fake = FakeBadgeAdapter.new
    fake.available = false
    plugin = FakeBadgePlugin.new(fake)

    dispatch_command(plugin, "badge.supported").data.as_bool.should be_false
    dispatch_command(plugin, "badge.set", {"count" => 3}).data.as_bool.should be_false
    plugin.state["supported"].as_bool.should be_false
  end
end

# --- haptics ----------------------------------------------------------------

private class FakeHapticsAdapter < Positron::Plugins::HapticsAdapter
  property taps = [] of Int32
  property buzzes = [] of Int32

  def supported? : Bool
    true
  end

  def tap(style : Int32) : Nil
    @taps << style
  end

  def vibrate(ms : Int32) : Nil
    @buzzes << ms
  end
end

private class FakeHapticsPlugin < Positron::Plugins::Haptics
  def initialize(@fake : FakeHapticsAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::Haptics do
  it "maps style labels to the shared vocabulary" do
    fake = FakeHapticsAdapter.new
    plugin = FakeHapticsPlugin.new(fake)

    dispatch_command(plugin, "haptics.tap", {"style" => "heavy"})
    dispatch_command(plugin, "haptics.tap", {"style" => "selection"})
    dispatch_command(plugin, "haptics.tap", {"style" => "medium"})
    dispatch_command(plugin, "haptics.tap", {"style" => "light"})
    dispatch_command(plugin, "haptics.tap") # default light
    fake.taps.should eq([
      Positron::Plugins::HapticsStyle::STYLE_HEAVY,
      Positron::Plugins::HapticsStyle::STYLE_SELECTION,
      Positron::Plugins::HapticsStyle::STYLE_MEDIUM,
      Positron::Plugins::HapticsStyle::STYLE_LIGHT,
      Positron::Plugins::HapticsStyle::STYLE_LIGHT,
    ])
  end

  it "vibrates with the requested duration" do
    fake = FakeHapticsAdapter.new
    plugin = FakeHapticsPlugin.new(fake)

    dispatch_command(plugin, "haptics.vibrate", {"ms" => 250})
    dispatch_command(plugin, "haptics.vibrate")
    fake.buzzes.should eq([250, 30])
  end
end

# --- share ------------------------------------------------------------------

private class FakeShareAdapter < Positron::Plugins::ShareAdapter
  property last_subject = ""
  property last_text = ""
  property result = true

  def supported? : Bool
    true
  end

  def share_text(subject : String, text : String) : Bool
    @last_subject = subject
    @last_text = text
    @result
  end
end

private class FakeSharePlugin < Positron::Plugins::Share
  def initialize(@fake : FakeShareAdapter)
    @adapter = @fake
  end
end

describe Positron::Plugins::Share do
  it "hands subject and text to the sheet" do
    fake = FakeShareAdapter.new
    plugin = FakeSharePlugin.new(fake)

    result = dispatch_command(plugin, "share.text",
      {"subject" => "News", "text" => "Read this"})
    result.data.as_bool.should be_true
    fake.last_subject.should eq("News")
    fake.last_text.should eq("Read this")
  end

  it "desktop fallback copies through the clipboard plugin when wired" do
    adapter = Positron::Plugins::DesktopShareAdapter.new
    adapter.clipboard = ->(text : String) { text.includes?("Body") }
    ok = adapter.share_text("Subject", "Body")
    ok.should be_true
  end

  it "desktop fallback reports false without a clipboard" do
    adapter = Positron::Plugins::DesktopShareAdapter.new
    adapter.share_text("Subject", "Body").should be_false
  end
end

# --- filesystem user_dir + theme reduced_motion ------------------------------

describe "sysports extensions" do
  it "fs.user_dir answers through the sysports mapping" do
    plugin = Positron::Plugins::Filesystem.new

    result = dispatch_command(plugin, "fs.user_dir", {"name" => "documents"})
    result.success.should be_true
    result.error.should be_nil
    # Either a path (macOS/Linux with xdg-user-dir) or JSON null on a
    # platform without the folder — never an error.
    (result.data.as_s? || result.data.as_nil).should_not be_nil
  end

  it "ThemeInfo carries reduced_motion with a default" do
    info = Positron::Plugins::ThemeInfo.new(
      mode: "light", accent_color: nil, material_you: false, high_contrast: false)
    info.reduced_motion.should be_false

    from_json = Positron::Plugins::ThemeInfo.from_json(
      %({"mode":"dark","accent_color":null,"material_you":false,"high_contrast":true,"reduced_motion":true}))
    from_json.reduced_motion.should be_true
  end
end
