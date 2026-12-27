require "spec"
require "../src/sysports"

describe Sysports::UserDirs do
  after_each do
    Sysports::UserDirs.use(nil)
  end

  it "home falls back to the working directory without HOME/USERPROFILE" do
    home_key = {% if flag?(:win32) %} "USERPROFILE" {% else %} "HOME" {% end %}
    old = ENV[home_key]?
    ENV.delete(home_key)
    begin
      Sysports::UserDirs.home.should eq(Dir.current)
    ensure
      ENV[home_key] = old if old
    end
  end

  it "routes through the installed override" do
    override = FakeDirs.new
    Sysports::UserDirs.use(override)
    Sysports::UserDirs.home.should eq("/fake/home")
    Sysports::UserDirs.config.should eq("/fake/home/config")
    Sysports::UserDirs.data.should eq("/fake/home/files")
    Sysports::UserDirs.cache.should eq("/fake/home/cache")
    Sysports::UserDirs.user_dir("DOCUMENTS").should eq("/fake/home/Documents")
    Sysports::UserDirs.documents.should eq("/fake/home/Documents")
    Sysports::UserDirs.pictures.should eq("/fake/home/Pictures")
  end

  it "desktop mapping: config/data/cache sit under home" do
    Sysports::UserDirs.use(nil)
    home = Sysports::UserDirs.home
    config = Sysports::UserDirs.config
    data = Sysports::UserDirs.data
    cache = Sysports::UserDirs.cache
    config.should start_with(home)
    data.should start_with(home)
    cache.should start_with(home)
    config.should_not eq(data) unless {{ flag?(:darwin) }}
    cache.should_not eq(config)
  end
end

class FakeDirs < Sysports::UserDirs::Implementation
  def home : String
    "/fake/home"
  end

  def config : String
    "/fake/home/config"
  end

  def data : String
    "/fake/home/files"
  end

  def cache : String
    "/fake/home/cache"
  end

  def user_dir(name : String) : String?
    "/fake/home/#{name.downcase.capitalize}"
  end
end
