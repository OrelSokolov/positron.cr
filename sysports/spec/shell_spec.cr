require "spec"
require "../src/sysports"

private class FakeShell < Sysports::Shell::Override
  property last_url : String?
  property last_reveal : String?
  property last_open : String?
  property result : Bool = true

  def open_url(url : String) : Bool
    @last_url = url
    @result
  end

  def reveal(path : String) : Bool
    @last_reveal = path
    @result
  end

  def open_path(path : String) : Bool
    @last_open = path
    @result
  end
end

describe Sysports::Shell do
  after_each do
    Sysports::Shell.use(nil)
  end

  it "routes through the installed override" do
    fake = FakeShell.new
    Sysports::Shell.use(fake)
    Sysports::Shell.open_url("https://example.com").should be_true
    fake.last_url.should eq("https://example.com")
    Sysports::Shell.reveal("/tmp/x.txt").should be_true
    fake.last_reveal.should eq("/tmp/x.txt")
    Sysports::Shell.open_path("/tmp/x.txt").should be_true
    fake.last_open.should eq(File.expand_path("/tmp/x.txt"))
  end

  it "reports the override's refusal" do
    fake = FakeShell.new
    fake.result = false
    Sysports::Shell.use(fake)
    Sysports::Shell.open_url("https://example.com").should be_false
  end

  it "open_path of a missing file fails (desktop native path)" do
    Sysports::Shell.use(nil)
    missing = "/definitely/not/a/real/path/sysports-spec.txt"
    Sysports::Shell.open_path(missing).should be_false
  end
end
