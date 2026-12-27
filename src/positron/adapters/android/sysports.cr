require "log"
require "base64"
require "sysports"
require "./shim"
require "./jni"

module Positron
  module Adapters
    module Android
      # The sysports Storage SAF bridge + allowed roots, installed
      # alongside UserDirs at host boot (content:// document uris from
      # the tree picker route through the bridge's tree* Java methods;
      # POSIX writes outside the app-owned dirs are refused).
      class StorageBridge
        def self.install! : Nil
          Sysports::Storage.use_saf(AndroidSafBridge.new)
          Sysports::Storage.use_allowed_roots { allowed_dirs }
        end

        # App-owned dirs the platform guarantees writable through
        # POSIX (files/cache/home + per-type external dirs).
        def self.allowed_dirs : Array(String)
          [UserDirs::DIR_HOME, UserDirs::DIR_CACHE, UserDirs::DIR_FILES,
           UserDirs::DIR_DOCUMENTS, UserDirs::DIR_DOWNLOADS,
           UserDirs::DIR_PICTURES, UserDirs::DIR_MUSIC,
           UserDirs::DIR_VIDEOS].map { |which| UserDirs.dir_for(which) }
            .compact.uniq
        end

        # JNI-backed SafBridge: the wire protocol is the shard's
        # (stat/list are tab-separated strings; reads/writes travel
        # as base64 — the bridge takes no byte[] through the seam).
        class AndroidSafBridge
          include Sysports::Storage::SafBridge

          def initialize
          end

          private def bridge : Positron::Adapters::Android::LibJNI::JObject
            LibShim.positron_shim_bridge
          end

          private def jni
            Positron::Adapters::Android::JNI.instance
          end

          private def call_string(name : String, sig : String,
                                  args : Array(Int64)) : String?
            jni.call_string(bridge, name, sig, args)
          end

          def tree_root(tree_uri : String) : String?
            call_string("treeRoot", "(Ljava/lang/String;)Ljava/lang/String;",
              [jni.to_java(tree_uri).address.to_i64])
          end

          def tree_stat(uri : String) : String?
            call_string("treeStat", "(Ljava/lang/String;)Ljava/lang/String;",
              [jni.to_java(uri).address.to_i64])
          end

          def tree_list(dir_uri : String) : String?
            call_string("treeList", "(Ljava/lang/String;)Ljava/lang/String;",
              [jni.to_java(dir_uri).address.to_i64])
          end

          def tree_read(uri : String, offset : Int64, len : Int32) : Bytes?
            chunk = call_string("treeRead", "(Ljava/lang/String;JI)Ljava/lang/String;",
              [jni.to_java(uri).address.to_i64, offset, len.to_i64])
            return nil unless chunk
            chunk.empty? ? Bytes.empty : Base64.decode(chunk)
          rescue ex
            Log.error(exception: ex) { "treeRead failed" }
            nil
          end

          def tree_write(uri : String, bytes : Bytes, append : Bool) : Bool
            jni.call_bool(bridge, "treeWrite",
              "(Ljava/lang/String;Ljava/lang/String;Z)Z",
              [jni.to_java(uri).address.to_i64,
               jni.to_java(Base64.strict_encode(bytes)).address.to_i64,
               append ? 1_i64 : 0_i64])
          end

          def tree_create(parent_uri : String, name : String, dir : Bool) : String?
            call_string("treeCreate", "(Ljava/lang/String;Ljava/lang/String;Z)Ljava/lang/String;",
              [jni.to_java(parent_uri).address.to_i64,
               jni.to_java(name).address.to_i64,
               dir ? 1_i64 : 0_i64])
          end

          def tree_delete(uri : String) : Bool
            jni.call_bool(bridge, "treeDelete", "(Ljava/lang/String;)Z",
              [jni.to_java(uri).address.to_i64])
          end

          def tree_rename(uri : String, new_name : String) : String?
            call_string("treeRename", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;",
              [jni.to_java(uri).address.to_i64,
               jni.to_java(new_name).address.to_i64])
          end
        end
      end

      # The sysports UserDirs override for Android: app sandbox dirs
      # come from the Activity's Context through the JNI bridge
      # (userDir ids: 0 files / 1 cache / 2 home / 3 documents /
      # 4 downloads / 5 pictures / 6 music / 7 videos — the same ids
      # egui.cr's system port uses). Installed once at host boot;
      # `fs.user_dir` on the filesystem plugin routes through it.
      class UserDirs
        Log = ::Log.for("positron.android.sysports")

        DIR_FILES     = 0
        DIR_CACHE     = 1
        DIR_HOME      = 2
        DIR_DOCUMENTS = 3
        DIR_DOWNLOADS = 4
        DIR_PICTURES  = 5
        DIR_MUSIC     = 6
        DIR_VIDEOS    = 7

        def self.install! : Nil
          Sysports::UserDirs.use(AndroidUserDirs.new)
        end

        # One dir by its bridge id (nil when the platform has none) —
        # shared with StorageBridge's allowed-roots mapping.
        def self.dir_for(which : Int32) : String?
          AndroidUserDirs.dir_for(which)
        end

        # `user_dir` names → bridge ids.
        NAME_TO_DIR = {
          "DOCUMENTS" => DIR_DOCUMENTS,
          "DOWNLOADS" => DIR_DOWNLOADS,
          "PICTURES"  => DIR_PICTURES,
          "MUSIC"     => DIR_MUSIC,
          "VIDEOS"    => DIR_VIDEOS,
        }

        class AndroidUserDirs < Sysports::UserDirs::Implementation
          # One dir by bridge id, cached (dirs never move) — the shared
          # seam behind #home/#cache/#user_dir and
          # StorageBridge.allowed_dirs.
          def self.dir_for(which : Int32) : String?
            @@dir_cache[which] ||= begin
              bridge = LibShim.positron_shim_bridge
              JNI.instance.call_string(bridge, "userDir", "(I)Ljava/lang/String;",
                [which.to_i64])
            end
          rescue ex
            UserDirs::Log.error(exception: ex) { "userDir(#{which}) failed" }
            nil
          end

          def home : String
            cached_dir(UserDirs::DIR_HOME) || Dir.current
          end

          def config : String
            cached_dir(UserDirs::DIR_FILES) || home
          end

          def data : String
            cached_dir(UserDirs::DIR_FILES) || home
          end

          def cache : String
            cached_dir(UserDirs::DIR_CACHE) || File.join(home, "cache")
          end

          def user_dir(name : String) : String?
            which = UserDirs::NAME_TO_DIR[name]?
            return nil unless which
            cached_dir(which)
          end

          # One JNI roundtrip per dir id, cached (dirs never move).
          private def cached_dir(which : Int32) : String?
            AndroidUserDirs.dir_for(which)
          end

          @@dir_cache = {} of Int32 => String?
        end
      end
    end
  end
end
