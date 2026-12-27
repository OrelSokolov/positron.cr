require "spec"
require "file_utils"
require "../src/sysports"

private class Settings
  include JSON::Serializable

  property theme : String = "light"
  property volume : Int32 = 50

  def initialize
  end
end

describe Sysports::AppConfig do
  tmp = File.join(Dir.tempdir, "sysports-appconfig-#{Random.new.hex(8)}")

  before_each do
    Sysports::AppConfig.use(tmp)
  end

  after_each do
    Sysports::AppConfig.use(nil)
    FileUtils.rm_rf(tmp)
  end

  it "load yields the default when the file is missing" do
    s = Sysports::AppConfig.load("app", Settings.new)
    s.theme.should eq("light")
    s.volume.should eq(50)
  end

  it "save/load round-trips a config" do
    s = Settings.new
    s.theme = "dark"
    s.volume = 7
    Sysports::AppConfig.save("app", s)
    loaded = Sysports::AppConfig.load("app", Settings.new)
    loaded.theme.should eq("dark")
    loaded.volume.should eq(7)
  end

  it "corrupt JSON yields the default" do
    FileUtils.mkdir_p(Sysports::AppConfig.dir("app"))
    File.write(Sysports::AppConfig.path("app"), "{ not json")
    s = Sysports::AppConfig.load("app", Settings.new)
    s.theme.should eq("light")
  end

  it "separates configs by name" do
    a = Settings.new
    a.theme = "dark"
    b = Settings.new
    b.theme = "solarized"
    Sysports::AppConfig.save("app", a, "main")
    Sysports::AppConfig.save("app", b, "other")
    Sysports::AppConfig.load("app", Settings.new, "main").theme.should eq("dark")
    Sysports::AppConfig.load("app", Settings.new, "other").theme.should eq("solarized")
  end
end
