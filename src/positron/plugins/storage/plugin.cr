require "json"
require "base64"
require "log"
require "sysports"

module Positron::Plugins
  # Storage plugin: the door through which the frontend turns a
  # folder-picker result (or any user-chosen location) into a root it
  # then reads and writes (egui.cr SystemPorts::Storage/FileImport
  # parity).
  #
  # Handles are opaque Strings — real filesystem paths on desktops,
  # Android SAF tree document uris (`content://…`, kept alive by a
  # persistable grant). Every node carries its own handle (children
  # are listed, not path-joined).
  #
  # Exposes to the frontend:
  #   - storage.pick_folder()               → handle | null
  #     (Android: the SAF tree picker; desktops have real paths — null)
  #   - storage.resolve_pick(pick)          → handle | null
  #   - storage.stat(handle)                → {name, dir, size, mtime, handle} | null
  #   - storage.exists(handle)              → Bool
  #   - storage.entries(handle)             → [{name, dir, size, mtime, handle}] | null
  #   - storage.child(handle, name)         → Entry | null
  #   - storage.resolve(root, rel)          → Entry | null (rel is chrooted)
  #   - storage.read_chunk(handle, offset, len) → {data: base64, bytes: n} | null
  #   - storage.read_text(handle)           → String | null
  #   - storage.write(handle, {data: base64, append?}) → Bool
  #   - storage.create(parent, {name, dir?})  → handle | null
  #   - storage.delete(handle)              → Bool
  #   - storage.rename(handle, newName)     → handle | null
  #   - storage.mkdir_rel(root, rel)        → handle | null
  #   - storage.write_rel(root, {rel, data: base64}) → Bool
  #   - storage.import_file({source, destDir}) → name | null (streamed,
  #     collision-safe "name 2.ext" suffix)
  #   - storage.display_name(handle)        → String
  #
  # All commands fail soft (null/false): a refused location is data,
  # not an exception. Reads/writes ride the JSON bridge as base64;
  # large binaries belong on the virtual HTTP host (future work).
  class StoragePlugin < Positron::Plugin
    Log = ::Log.for("positron.plugins.storage")

    def name : String
      "storage"
    end

    def supported_platforms : Array(Symbol)
      [:desktop, :android, :ios]
    end

    def manifest : Hash(String, Positron::CommandManifest)
      handle_arg = Positron::ArgumentManifest.new(name: "handle", type: "String")
      name_arg = Positron::ArgumentManifest.new(name: "name", type: "String")
      data_arg = Positron::ArgumentManifest.new(name: "data", type: "String")
      rel_arg = Positron::ArgumentManifest.new(name: "rel", type: "String")

      {
        "storage.pick_folder" => Positron::CommandManifest.new(
          name: "storage.pick_folder", returns: "String?"),
        "storage.resolve_pick" => Positron::CommandManifest.new(
          name: "storage.resolve_pick", args: [handle_arg], returns: "String?"),
        "storage.stat" => Positron::CommandManifest.new(
          name: "storage.stat", args: [handle_arg], returns: "Object"),
        "storage.exists" => Positron::CommandManifest.new(
          name: "storage.exists", args: [handle_arg], returns: "Bool"),
        "storage.entries" => Positron::CommandManifest.new(
          name: "storage.entries", args: [handle_arg], returns: "Array"),
        "storage.child" => Positron::CommandManifest.new(
          name: "storage.child", args: [handle_arg, name_arg], returns: "Object"),
        "storage.resolve" => Positron::CommandManifest.new(
          name: "storage.resolve", args: [handle_arg, rel_arg], returns: "Object"),
        "storage.read_chunk" => Positron::CommandManifest.new(
          name: "storage.read_chunk", args: [handle_arg,
                                             Positron::ArgumentManifest.new(name: "offset", type: "Int32"),
                                             Positron::ArgumentManifest.new(name: "len", type: "Int32")],
          returns: "Object"),
        "storage.read_text" => Positron::CommandManifest.new(
          name: "storage.read_text", args: [handle_arg], returns: "String?"),
        "storage.write" => Positron::CommandManifest.new(
          name: "storage.write", args: [handle_arg, data_arg,
                                        Positron::ArgumentManifest.new(name: "append", type: "Bool")],
          returns: "Bool"),
        "storage.create" => Positron::CommandManifest.new(
          name: "storage.create", args: [handle_arg, name_arg,
                                         Positron::ArgumentManifest.new(name: "dir", type: "Bool")],
          returns: "String?"),
        "storage.delete" => Positron::CommandManifest.new(
          name: "storage.delete", args: [handle_arg], returns: "Bool"),
        "storage.rename" => Positron::CommandManifest.new(
          name: "storage.rename", args: [handle_arg, name_arg], returns: "String?"),
        "storage.mkdir_rel" => Positron::CommandManifest.new(
          name: "storage.mkdir_rel", args: [handle_arg, rel_arg], returns: "String?"),
        "storage.write_rel" => Positron::CommandManifest.new(
          name: "storage.write_rel", args: [handle_arg, rel_arg, data_arg],
          returns: "Bool"),
        "storage.import_file" => Positron::CommandManifest.new(
          name: "storage.import_file", args: [
          Positron::ArgumentManifest.new(name: "source", type: "String"),
          Positron::ArgumentManifest.new(name: "destDir", type: "String"),
        ],
          returns: "String?"),
        "storage.display_name" => Positron::CommandManifest.new(
          name: "storage.display_name", args: [handle_arg], returns: "String"),
      }
    end

    def bind(registry : Positron::CommandRegistry, state : Positron::StateManager)
      register(registry, "storage.pick_folder") do |_args|
        json_nil_or(pick_folder)
      end

      register(registry, "storage.resolve_pick") do |args|
        json_nil_or(Sysports::Storage.resolve_pick(str(args, "handle")))
      end

      register(registry, "storage.stat") do |args|
        json_entry(Sysports::Storage.stat(str(args, "handle")))
      end

      register(registry, "storage.exists") do |args|
        Sysports::Storage.exists?(str(args, "handle"))
      end

      register(registry, "storage.entries") do |args|
        entries = Sysports::Storage.entries(str(args, "handle"))
        entries ? JSON.parse(entries.map { |e| entry_json(e) }.to_json) : JSON.parse("null")
      end

      register(registry, "storage.child") do |args|
        json_entry(Sysports::Storage.child(str(args, "handle"), str(args, "name")))
      end

      register(registry, "storage.resolve") do |args|
        json_entry(Sysports::Storage.resolve(str(args, "handle"), str(args, "rel")))
      end

      register(registry, "storage.read_chunk") do |args|
        chunk = Sysports::Storage.read_chunk(str(args, "handle"),
          int64(args, "offset"), int32(args, "len"))
        next JSON.parse("null") unless chunk
        JSON.parse({data: Base64.strict_encode(chunk), bytes: chunk.size}.to_json)
      end

      register(registry, "storage.read_text") do |args|
        json_nil_or(Sysports::Storage.read_text(str(args, "handle")))
      end

      register(registry, "storage.write") do |args|
        Sysports::Storage.write(str(args, "handle"),
          Base64.decode(str(args, "data")), bool(args, "append", false))
      end

      register(registry, "storage.create") do |args|
        json_nil_or(Sysports::Storage.create(str(args, "handle"),
          str(args, "name"), bool(args, "dir", false)))
      end

      register(registry, "storage.delete") do |args|
        Sysports::Storage.delete(str(args, "handle"))
      end

      register(registry, "storage.rename") do |args|
        json_nil_or(Sysports::Storage.rename(str(args, "handle"), str(args, "name")))
      end

      register(registry, "storage.mkdir_rel") do |args|
        json_nil_or(Sysports::Storage.mkdir_rel(str(args, "handle"), str(args, "rel")))
      end

      register(registry, "storage.write_rel") do |args|
        Sysports::Storage.write_rel(str(args, "handle"), str(args, "rel"),
          Base64.decode(str(args, "data")))
      end

      register(registry, "storage.import_file") do |args|
        json_nil_or(Sysports::FileImport.import(str(args, "source"),
          str(args, "destDir")))
      end

      register(registry, "storage.display_name") do |args|
        Sysports::Storage.display_name(str(args, "handle"))
      end
    end

    # --- Android: the SAF tree picker ---

    # Kind 3 on the bridge's safStart (ACTION_OPEN_DOCUMENT_TREE with
    # a persistable grant). Matches the file_picker adapter's SAF
    # wiring; the answer arrives as a saf_result event completed by
    # the AsyncBridge on the GUI fiber — this handler parks its
    # dispatch fiber on a channel until then (the dialogs plugin's
    # `ask` pattern).
    private def pick_folder : String?
      {% if flag?(:android) %}
        jni = Positron::Adapters::Android::JNI.instance
        channel = Channel(String?).new(1)
        seq = Positron::Adapters::Android::AsyncBridge.start do |payload|
          path = begin
            JSON.parse(payload)["path"]?.try(&.as_s?)
          rescue JSON::ParseException
            nil
          end
          channel.send(path)
          path
        end
        started = jni.call_bool(
          Positron::Adapters::Android::LibShim.positron_shim_bridge,
          "safStart", "(IILjava/lang/String;Ljava/lang/String;Ljava/lang/String;)Z",
          [seq.to_i64, 3_i64,
           jni.to_java("*/*").address.to_i64,
           jni.to_java("").address.to_i64,
           jni.to_java("").address.to_i64])
        unless started
          Positron::Adapters::Android::AsyncBridge.cancel(seq)
          return nil
        end
        channel.receive
      {% else %}
        nil
      {% end %}
    end

    # --- helpers ---

    private def entry_json(entry : Sysports::Storage::Entry)
      {name: entry.name, dir: entry.dir, size: entry.size,
       mtime: entry.mtime, handle: entry.handle}
    end

    private def json_entry(entry : Sysports::Storage::Entry?) : JSON::Any
      entry ? JSON.parse(entry_json(entry).to_json) : JSON.parse("null")
    end

    private def json_nil_or(value : String?) : JSON::Any
      value ? JSON.parse(value.to_json) : JSON.parse("null")
    end

    private def register(registry : Positron::CommandRegistry, name : String,
                         &block : JSON::Any -> _)
      registry.register(name) do |request|
        begin
          data = block.call(request.args)
          Positron::CommandResult.new(
            success: true,
            data: data.is_a?(JSON::Any) ? data : JSON.parse(data.to_json)
          )
        rescue ex
          Log.error { "#{name} failed: #{ex.message}" }
          Positron::CommandResult.new(
            success: false,
            data: JSON.parse("null"),
            error: "#{name} failed: #{ex.message}"
          )
        end
      end
    end

    private def str(args : JSON::Any, key : String) : String
      args[key]?.try(&.as_s?) || ""
    end

    private def int32(args : JSON::Any, key : String) : Int32
      args[key]?.try(&.as_i?) || 0
    end

    private def int64(args : JSON::Any, key : String) : Int64
      args[key]?.try(&.as_i?).try(&.to_i64) || 0_i64
    end

    private def bool(args : JSON::Any, key : String, fallback : Bool) : Bool
      args[key]?.try(&.as_bool?) || fallback
    end
  end
end
