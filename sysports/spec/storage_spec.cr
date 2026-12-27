require "spec"
require "file_utils"
require "../src/sysports"

# A fake SAF bridge: an in-memory content:// tree answering the wire
# protocol, so the SAF code paths are covered headless (desktop specs
# would otherwise only exercise real paths).
private class FakeSafTree
  include Sysports::Storage::SafBridge

  # dir uri → {name → child uri}; file uri → {bytes, mtime}.
  @dirs = {"content://tree/root" => {"notes" => "content://tree/root/notes",
                                     "a.txt" => "content://tree/root/a.txt"},
           "content://tree/root/notes" => {"todo.md" => "content://tree/root/notes/todo.md"}}
  @files = {"content://tree/root/a.txt"         => "hello".to_slice,
            "content://tree/root/notes/todo.md" => "task".to_slice}

  property write_log = [] of {uri: String, append: Bool, size: Int32}
  property created = [] of {parent: String, name: String, dir: Bool}
  property deleted = [] of String

  def add_file(parent : String, name : String, uri : String, bytes : String) : Nil
    (@dirs[parent] ||= {} of String => String)[name] = uri
    @files[uri] = bytes.to_slice
  end

  def tree_root(tree_uri : String) : String?
    tree_uri.ends_with?("/root") ? "content://tree/root" : nil
  end

  def tree_stat(uri : String) : String?
    if @dirs.has_key?(uri)
      "D\t0\t0\t" + File.basename(uri)
    elsif (bytes = @files[uri]?)
      "F\t#{bytes.size}\t0\t#{File.basename(uri)}"
    else
      nil
    end
  end

  def tree_list(dir_uri : String) : String?
    return nil unless @dirs.has_key?(dir_uri)
    lines = @dirs[dir_uri].map do |name, uri|
      if @dirs.has_key?(uri)
        "#{name}\tD\t0\t0\t#{uri}"
      else
        bytes = @files[uri]?
        "#{name}\tF\t#{bytes.try(&.size) || 0}\t0\t#{uri}"
      end
    end
    lines.join('\n')
  end

  def tree_read(uri : String, offset : Int64, len : Int32) : Bytes?
    bytes = @files[uri]?
    return nil unless bytes
    return Bytes.empty if offset >= bytes.size
    available = (bytes.size - offset).to_i32
    slice = bytes[offset.to_i, {len, available}.min]
    slice
  end

  def tree_write(uri : String, bytes : Bytes, append : Bool) : Bool
    return false unless @files.has_key?(uri)
    existing = @files[uri]
    @files[uri] = append ? existing + bytes : bytes
    @write_log << {uri: uri, append: append, size: bytes.size}
    true
  end

  def tree_create(parent_uri : String, name : String, dir : Bool) : String?
    return nil unless @dirs.has_key?(parent_uri)
    uri = "#{parent_uri}/#{name}"
    return nil if @dirs[parent_uri].has_key?(name)
    if dir
      @dirs[uri] = {} of String => String
    else
      @files[uri] = Bytes.empty
    end
    (@dirs[parent_uri] ||= {} of String => String)[name] = uri
    @created << {parent: parent_uri, name: name, dir: dir}
    uri
  end

  def tree_delete(uri : String) : Bool
    @files.delete(uri)
    @dirs.delete(uri)
    @deleted << uri
    @dirs.each_value { |children| children.reject! { |_, child| child == uri } }
    true
  end

  def tree_rename(uri : String, new_name : String) : String?
    return nil unless @files.has_key?(uri) || @dirs.has_key?(uri)
    target = "#{uri.rchop(File.basename(uri))}#{new_name}"
    if (bytes = @files.delete(uri))
      @files[target] = bytes
    else
      @dirs[target] = @dirs.delete(uri).not_nil!
    end
    @dirs.each_value { |children| children.each_key { |name| } }
    target
  end
end

def temp_tree_dir : String
  dir = File.join(Dir.tempdir, "sysports-storage-#{Random.new.hex(8)}")
  FileUtils.mkdir_p(dir)
  dir
end

describe Sysports::Storage do
  after_each do
    Sysports::Storage.use_saf(nil)
    Sysports::Storage.use_allowed_roots
  end

  # --- real-path behavior (the desktop contract) ---

  it "stats, lists and reads plain paths" do
    dir = temp_tree_dir
    File.write(File.join(dir, "a.txt"), "hello")

    stat = Sysports::Storage.stat(File.join(dir, "a.txt"))
    stat.not_nil!.name.should eq("a.txt")
    stat.not_nil!.dir.should be_false
    stat.not_nil!.size.should eq(5)

    entries = Sysports::Storage.entries(dir).not_nil!
    entries.map(&.name).should eq(["a.txt"])

    chunk = Sysports::Storage.read_chunk(File.join(dir, "a.txt"), 1_i64, 3)
    chunk.should eq("ell".to_slice)
    Sysports::Storage.read_chunk(File.join(dir, "a.txt"), 5_i64, 3)
      .should eq(Bytes.empty)

    Sysports::Storage.read_text(File.join(dir, "a.txt")).should eq("hello")
    FileUtils.rm_rf(dir)
  end

  it "writes, creates, renames, deletes" do
    dir = temp_tree_dir

    Sysports::Storage.write(File.join(dir, "w.txt"), "data".to_slice).should be_true
    Sysports::Storage.create(dir, "sub", true).should eq(File.join(dir, "sub"))
    Sysports::Storage.create(dir, "sub", true).should be_nil # exists
    Sysports::Storage.rename(File.join(dir, "w.txt"), "x.txt")
      .should eq(File.join(dir, "x.txt"))
    Sysports::Storage.delete(File.join(dir, "x.txt")).should be_true
    Sysports::Storage.exists?(File.join(dir, "x.txt")).should be_false
    FileUtils.rm_rf(dir)
  end

  it "resolve/child/walk/mkdir_rel/write_rel composites" do
    dir = temp_tree_dir
    FileUtils.mkdir_p(File.join(dir, "nested", "deep"))

    Sysports::Storage.resolve(dir, "nested/deep").not_nil!.dir.should be_true
    # `..` segments are dropped (FTP-chroot style): "../nested/deep"
    # collapses to "nested/deep" — it can never escape the root.
    Sysports::Storage.resolve(dir, "../nested/deep")
      .not_nil!.dir.should be_true
    Sysports::Storage.child(dir, "nested").not_nil!.dir.should be_true

    File.write(File.join(dir, "nested", "deep", "f.txt"), "x")
    seen = [] of String
    Sysports::Storage.walk(dir) { |rel, _e| seen << rel }
    seen.should eq(["nested/deep/f.txt"])

    Sysports::Storage.mkdir_rel(dir, "a/b/c").should eq(File.join(dir, "a", "b", "c"))
    Sysports::Storage.write_rel(dir, "a/b/c/new.txt", "bytes".to_slice).should be_true
    File.read(File.join(dir, "a", "b", "c", "new.txt")).should eq("bytes")
    FileUtils.rm_rf(dir)
  end

  it "resolve_pick keeps real paths inside allowed roots only" do
    dir = temp_tree_dir
    Sysports::Storage.use_allowed_roots { [dir] }
    Sysports::Storage.resolve_pick(File.join(dir, "x")).should eq(File.join(dir, "x"))
    Sysports::Storage.resolve_pick("/etc/passwd").should be_nil
    Sysports::Storage.resolve_pick("content://x").should be_nil # no bridge
    FileUtils.rm_rf(dir)
  end

  # --- SAF behavior (content:// through the fake bridge) ---

  it "routes content uris through the installed bridge" do
    fake = FakeSafTree.new
    Sysports::Storage.use_saf(fake)

    root = Sysports::Storage.resolve_pick("content://tree/root").not_nil!
    root.should eq("content://tree/root")

    stat = Sysports::Storage.stat(root).not_nil!
    stat.dir.should be_true

    entries = Sysports::Storage.entries(root).not_nil!
    entries.map(&.name).sort.should eq(["a.txt", "notes"])

    file = Sysports::Storage.child(root, "a.txt").not_nil!
    file.size.should eq(5)
    Sysports::Storage.read_chunk(file.handle, 1_i64, 3).should eq("ell".to_slice)
    Sysports::Storage.read_text(file.handle).should eq("hello")

    nested = Sysports::Storage.resolve(root, "notes/todo.md").not_nil!
    Sysports::Storage.read_text(nested.handle).should eq("task")
  end

  it "mutates a SAF tree: create/write/rename/delete" do
    fake = FakeSafTree.new
    Sysports::Storage.use_saf(fake)
    root = "content://tree/root"

    Sysports::Storage.write_rel(root, "new/one.txt", "abc".to_slice).should be_true
    one = Sysports::Storage.resolve(root, "new/one.txt").not_nil!
    one.size.should eq(3)
    fake.write_log.size.should eq(1) # single small piece
    fake.created.map(&.[:name]).should contain("new")

    target = Sysports::Storage.rename(one.handle, "two.txt").not_nil!
    Sysports::Storage.stat(target).not_nil!.name.should eq("two.txt")
    Sysports::Storage.stat(one.handle).should be_nil

    Sysports::Storage.delete(target).should be_true
    Sysports::Storage.stat(target).should be_nil
  end

  it "walks a SAF tree through the bridge" do
    fake = FakeSafTree.new
    Sysports::Storage.use_saf(fake)

    seen = [] of String
    Sysports::Storage.walk("content://tree/root") { |rel, _e| seen << rel }
    seen.sort.should eq(["a.txt", "notes/todo.md"])
  end
end

describe Sysports::FileImport do
  after_each do
    Sysports::Storage.use_saf(nil)
    Sysports::Storage.use_allowed_roots
  end

  it "imports a real file into a real dir with collision suffixes" do
    src_dir = temp_tree_dir
    dst_dir = temp_tree_dir
    File.write(File.join(src_dir, "src.txt"), "content-1")

    # The source lives elsewhere, so its own name is free in dst.
    Sysports::FileImport.import(File.join(src_dir, "src.txt"), dst_dir)
      .should eq("src.txt")
    # Second import: the name collides → "src 2.txt".
    Sysports::FileImport.import(File.join(src_dir, "src.txt"), dst_dir)
      .should eq("src 2.txt")
    File.read(File.join(dst_dir, "src 2.txt")).should eq("content-1")
    FileUtils.rm_rf(src_dir)
    FileUtils.rm_rf(dst_dir)
  end

  it "imports from a SAF uri into a real dir" do
    fake = FakeSafTree.new
    Sysports::Storage.use_saf(fake)
    dir = temp_tree_dir

    name = Sysports::FileImport.import("content://tree/root/a.txt", dir)
    name.should eq("a.txt")
    File.read(File.join(dir, "a.txt")).should eq("hello")
    FileUtils.rm_rf(dir)
  end

  it "imports from a real path into a SAF tree" do
    fake = FakeSafTree.new
    Sysports::Storage.use_saf(fake)
    dir = temp_tree_dir
    File.write(File.join(dir, "local.md"), "doc")

    name = Sysports::FileImport.import(File.join(dir, "local.md"), "content://tree/root")
    name.should eq("local.md")
    imported = Sysports::Storage.resolve("content://tree/root", "local.md").not_nil!
    Sysports::Storage.read_text(imported.handle).should eq("doc")
    FileUtils.rm_rf(dir)
  end

  it "refuses a non-folder destination and reports nil" do
    dir = temp_tree_dir
    File.write(File.join(dir, "file.txt"), "x")
    Sysports::FileImport.import(File.join(dir, "file.txt"), File.join(dir, "file.txt"))
      .should be_nil
    FileUtils.rm_rf(dir)
  end
end
