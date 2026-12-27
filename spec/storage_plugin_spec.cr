require "../src/positron"
require "spec"
require "json"
require "file_utils"
require "base64"

# The storage plugin: headless specs against real temp dirs (the
# SAF wire paths are covered by the sysports shard's storage_spec
# with a fake bridge).

def dispatch_command(plugin : Positron::Plugin, name : String, args = {} of String => JSON::Any)
  registry = Positron::CommandRegistry.new
  state = Positron::StateManager.new
  plugin.bind(registry, state)
  request = Positron::CommandRequest.new(
    id: "spec", name: name, args: JSON.parse(args.to_json))
  registry.dispatch(request)
end

describe Positron::Plugins::StoragePlugin do
  it "pick_folder answers null on non-Android targets" do
    {% unless flag?(:android) %}
      plugin = Positron::Plugins::StoragePlugin.new
      dispatch_command(plugin, "storage.pick_folder").data.raw.should be_nil
    {% end %}
  end

  it "stats, lists and reads through the shard (real paths)" do
    dir = File.join(Dir.tempdir, "positron-storage-spec-#{Random::Secure.hex(6)}")
    FileUtils.mkdir_p(File.join(dir, "sub"))
    File.write(File.join(dir, "sub", "a.txt"), "payload")

    plugin = Positron::Plugins::StoragePlugin.new

    stat = dispatch_command(plugin, "storage.stat", {"handle" => dir})
    stat.data["dir"].as_bool.should be_true

    resolved = dispatch_command(plugin, "storage.resolve",
      {"handle" => dir, "rel" => "sub/a.txt"})
    resolved.data["name"].as_s.should eq("a.txt")
    resolved.data["size"].as_i.should eq(7)

    text = dispatch_command(plugin, "storage.read_text",
      {"handle" => File.join(dir, "sub", "a.txt")})
    text.data.as_s.should eq("payload")

    chunk = dispatch_command(plugin, "storage.read_chunk",
      {"handle" => File.join(dir, "sub", "a.txt"), "offset" => 1, "len" => 4})
    Base64.decode_string(chunk.data["data"].as_s).should eq("aylo")

    exists = dispatch_command(plugin, "storage.exists",
      {"handle" => File.join(dir, "sub", "a.txt")})
    exists.data.as_bool.should be_true

    FileUtils.rm_rf(dir)
  end

  it "writes, creates and imports through the shard" do
    dir = File.join(Dir.tempdir, "positron-storage-spec-#{Random::Secure.hex(6)}")
    FileUtils.mkdir_p(dir)
    src = File.join(dir, "src.txt")
    File.write(src, "import-me")

    plugin = Positron::Plugins::StoragePlugin.new

    written = dispatch_command(plugin, "storage.write",
      {"handle" => File.join(dir, "w.txt"),
       "data"   => Base64.strict_encode("stored".to_slice)})
    written.data.as_bool.should be_true
    File.read(File.join(dir, "w.txt")).should eq("stored")

    created = dispatch_command(plugin, "storage.create",
      {"handle" => dir, "name" => "made", "dir" => true})
    created.data.as_s.should eq(File.join(dir, "made"))

    imported = dispatch_command(plugin, "storage.import_file",
      {"source" => src, "destDir" => File.join(dir, "made")})
    imported.data.as_s.should eq("src.txt")
    File.read(File.join(dir, "made", "src.txt")).should eq("import-me")

    FileUtils.rm_rf(dir)
  end

  it "fails soft on refused handles" do
    plugin = Positron::Plugins::StoragePlugin.new

    stat = dispatch_command(plugin, "storage.stat", {"handle" => "/nonexistent/x"})
    stat.data.raw.should be_nil
    stat.success.should be_true # null is data, not an error

    pick = dispatch_command(plugin, "storage.resolve_pick", {"handle" => "/etc"})
    # No allowed-roots restriction on desktops: the handle resolves to
    # its expanded absolute path (expand_path makes "/etc" drive-
    # relative — e.g. "C:\etc" — on Windows).
    pick.data.as_s.should eq(File.expand_path("/etc"))

    # delete is idempotent: an already-absent handle answers true
    # (the egui contract — "not there anymore" is success).
    deleted = dispatch_command(plugin, "storage.delete", {"handle" => "/nonexistent/x"})
    deleted.data.as_bool.should be_true
  end

  it "exposes the manifest for the JS facade" do
    plugin = Positron::Plugins::StoragePlugin.new
    plugin.manifest.keys.should contain("storage.pick_folder")
    plugin.manifest.keys.should contain("storage.import_file")
    plugin.manifest.keys.should contain("storage.write_rel")
    plugin.supports?(:android).should be_true
  end
end
