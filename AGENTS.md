# Positron — Agent Notes

## What this is

Positron is a **cross-platform UI framework for JS + CSS apps with a
Crystal backend** — "Electron on Crystal": OS WebView instead of a bundled
Chromium (see `README.md`). The frontend
runs in the OS WebView; Crystal owns all state and logic; the native
shim (GTK/WebKitGTK on Linux) is a passive adapter. Assets embed at
compile time into a single binary.

Currently a **Linux + macOS (arm64) + Windows + Android (arm64) + iOS
(simulator, arm64) reference implementation** of the Host-Shim pattern
described in `positron-architecture.md`: Linux
uses GTK/WebKitGTK, macOS uses WKWebView/NSWindow/NSStatusItem through a
pure-Crystal Objective-C runtime layer (`adapters/macos/objc.cr` — see the
header comment there for the dispatch-strategy constraints of Crystal's
one-declaration-per-C-symbol rule), Windows uses WebView2 via the
vendored `webview.dll` (`adapters/windows/`). The macOS plugin
adapters are all real ports (notifications, clipboard, dialogs,
file_picker, save_file_dialog, display, theme — M5.3 in `ROADMAP.md`,
driven through the pure-Crystal ObjC runtime layer; and camera — an
AVFoundation port of the iOS adapter, `plugins/camera/macos.cr`; the
example streams frames to the frontend over a
`SchemeResponse.streaming` scheme endpoint, one chunk per frame with
backpressure — per-frame fetch polling caps ~20 fps and per-pixel
conversion on the GUI thread caps it single-digit; capture needs a
bundled TCC identity, a bare binary is killed by the TCC
privacy-violation abort). Android uses a
plain-Java Activity + android.webkit.WebView shim with a pure-Crystal
JNI layer (`adapters/android/jni.cr`, §7 of the architecture doc); the
C seam `android/positron_shim.c` owns the host thread and the
Java-thread→Crystal queue. The Android plugin adapters are real
(clipboard, theme, display, preferences, lifecycle, file_picker and
save_file_dialog over the SAF pickers, dialogs over AlertDialog,
notifications via NotificationManager, permissions via runtime
permission check/request, and camera — camera2 NDK capture in the
C seam, `plugins/camera/android.cr` pulls frames with
`latest_frame` over the virtual https host; the OS camera permission
is requested through the permissions bridge inside
`AndroidCameraAdapter#start`) — async native roundtrips (SAF picks,
dialog answers) ride the shim event queue and are completed by
`Adapters::Android::AsyncBridge` on the GUI fiber; adapters expose
callback overloads (blocking #pick/#save/#confirm/#prompt would
deadlock the event-loop pump, which is the GUI fiber). iOS follows
the **desktop** model, not the Android one: Crystal owns the main
thread, `EventLoop::IOS#run` hands the process to `UIApplicationMain`
and the WKWebView adapters (`adapters/ios/`) are a port of the macOS
WebKit machinery (own ObjC layer with UIKit links, no shim/queue); the
build reuses the patched-Crystal iOS toolchain from egui.cr
(`ios/build_ios.sh`). The iOS plugin adapters are stubs except the
camera plugin (`plugins/camera/ios.cr`) — a real in-process AVFoundation
bridge (WKWebView's getUserMedia runs in XPC processes no injection
reaches, so the host captures itself and the frontend pulls frames over
the app's custom URI scheme; see `ios/README.md`) — and save_file_dialog
(`plugins/save_file_dialog/ios.cr`) — a real UIDocumentPickerViewController
export-mode port (content staged to a temp file, `asCopy:YES` copies it
to the picked destination; #save blocks the run_on_main caller in a
nested default-mode run loop until the delegate IMP fires) — and
file_picker (`plugins/file_picker/ios.cr`) — a real
UIDocumentPickerViewController opening-mode port (`asCopy:YES` stages
a readable copy in the app container; `accept` maps to UTTypes with a
`UTType.data` fallback; same nested run loop). The easy four are
real ports too: theme (`UITraitCollection` dark mode +
`UIAccessibilityDarkerSystemColorsEnabled`), display (`UIScreen`
bounds/nativeBounds/maximumFramesPerSecond), preferences (the whole
map as one JSON string through NSUserDefaults) and clipboard
(`UIPasteboard` text/images, no file entries by design). Still stubs:
dialogs and notifications. iOS-plugin
IMP proc literals are assigned inside methods, never as class-body
initializers — the patched iOS Crystal (1.20.2) loses block locals in
class-var initializer procs (the egui.cr `tray_darwin.cr` pattern).
`README.md` carries a status checklist (done vs missing) — keep it in sync
with the actual state when features land.

## Build & Test

```bash
# Build all examples (writes logs to logs/). Parallel through the
# taskforge gem when `bundle install` has run (memory-aware worker
# width, per-worker compiler caches); sequential otherwise.
# TASKFORGE_JOBS=N forces the worker count.
bundle install            # once, enables the parallel pool
rake build:examples

# Build the hello example as an Android APK (arm64, into android/)
# Needs: SDK with NDK 25.2, build-tools 34+, platform 34, JDK,
# rsvg-convert or ImageMagick
rake build:android

# Build the hello example for the iOS simulator (arm64, install+launch)
# Needs: Xcode (license accepted, DEVELOPER_DIR exported), the patched
# Crystal iOS toolchain + sim libs from ~/egui.cr/tmp (see
# ios/build_ios.sh header — libgc must be built with
# -Denable_large_config=ON, else runtime dlopns abort with
# "Too many root sets" in the simulator), a working host homebrew crystal
rake build:ios

# Build EVERY example for a mobile target (sequential matrix — both
# pipeline scripts share their build dirs; artifacts fan into
# builds/android/<name>.apk resp. builds/ios/<name>.app, no launch)
rake build:android:all
rake build:ios:all

# macOS only: wrap the camera example into a .app bundle (camera
# capture needs a bundled NSCameraUsageDescription — see below).
# rake build:examples bundles it automatically on macOS; this task
# rebuilds binary + bundle on demand
rake build:camera_app

# Run the test suite (headless, no GUI required)
rake spec

# Build the positron CLI into bin/
rake build:cli

# Build + install + launch an example in the iOS simulator
# (every example works; bundle id cr.positron.<name>)
rake run:ios:hello
rake run:ios:camera

# Build + install + launch hello on a connected Android device/emulator
# (Linux-hosted APK pipeline — see android/build_android.sh)
rake run:android:hello

# Build a single example
crystal build examples/hello/hello.cr -o examples/hello/hello
```

Build orchestration lives in `crosspack.yml` (the [crosspack](https://rubygems.org/gems/crosspack)
gem, Ruby >= 3.2): `crosspack deps` verifies/installs the build-host
dependencies, `crosspack build` runs specs + CLI + all examples and fans
the binaries into `builds/<target>/`. On a Windows host `crosspack build`
runs the `windows` matrix entry with the real M5.2 adapters; on a macOS
host the `macos` matrix entry (darwin/arm64) builds the real WKWebView
adapters — the GTK/WebKitGTK host deps verify as satisfied on both
(Linux-only stacks, covered by `darwin:`/`windows:` stub rules).
`crosspack pack` packages the built artifacts per the `package:` section:
an MSI via WiX on Windows (`wix` from `dotnet tool install -g wix`),
deb/rpm on Linux. Keep the `version:` in `crosspack.yml` in sync
with `shard.yml`.

All examples must build cleanly and all specs must pass before a change
is considered done.

CI (`.github/workflows/ci.yml`) runs `crystal spec` (the main suite and
the `sysports` shard's own specs) and builds all examples plus the
`positron` CLI on Ubuntu, macOS and Windows runners; the built binaries
of each job are attached as per-OS artifacts (`positron-<os>`) for manual
smoke-testing. The macOS job builds the **real**
WKWebView/NSStatusItem adapters (pure-Crystal ObjC runtime layer, system
frameworks — no extra installs beyond `openssl@3` for secure_storage); the
Windows job builds the **real** M5.2 adapters (webview.dll is vendored
in-repo; SQLite links the SDK's winsqlite3 import lib; secure_storage
uses the OpenSSL DLLs bundled with Crystal). Plugin factories gate
platform requires by target flags so Linux C libraries never leak into
non-Linux link lines. Platform-specific specs (unix sockets, SQLite FFI)
are flag-gated.

## Requirements

- Crystal >= 1.10
- Linux: GTK 3, WebKitGTK 4.1, Ayatana AppIndicator 3 dev files,
  libnotify (notifications plugin), libsqlite3 dev files (opt-in SQLite
  plugin), rsvg-convert or ImageMagick + appimagetool (packaging)
- Android (`rake build:android`): Android SDK with NDK 25.2
  (`~/android-sdk/ndk/25.2.9519653`), build-tools 34+, platform
  android-34, a JDK (javac/keytool; d8 comes from build-tools; the
  build script prefers javac <= 17 — javac 21+ emits MethodParameters
  entries with null names that crash the d8 in build-tools 34) and
  rsvg-convert or ImageMagick (launcher icon). The static Crystal
  runtime libs (`libgc`/`libpcre2-8`/`libevent`, arm64) are vendored
  in `third_party/android/` — see its README.
- macOS: Xcode command line tools (includes `codesign`, used by
  `positron package` — ad-hoc by default, `MACOS_SIGN_IDENTITY` for a
  real certificate); the adapters use the system
  AppKit/WebKit frameworks through the pure-Crystal ObjC runtime layer
  (no bindings shard). secure_storage needs OpenSSL
  (`brew install openssl@3`)
- Windows: the Microsoft Edge WebView2 runtime (preinstalled on Win10/11)
  and the vendored `third_party/webview/webview.dll` (shipped next to the
  exe by `crosspack build`); Win10+ for the deep-links AF_UNIX handshake;
  the opt-in SQLite plugin links the system `winsqlite3.dll` (import
  library comes with the Windows SDK — no vendoring needed)

## Project layout

```
src/positron/
  event_bus.cr          # internal pub/sub (fibers per handler)
  async_work.cr         # background-work DSL + AsyncWork::Token/Job
                        # (async_job, cooperative pause/cancel)
  command_registry.cr   # JSON command dispatch + @[Command] macro
  state_manager.cr      # observable host state
  stream.cr             # Positron::Stream/StreamHub — push streaming
                        # to the frontend over the JS bridge (the
                        # no-server/no-port WebSocket/SSE analog;
                        # Host#start_stream, stream.cancel command)
  plugin.cr             # base plugin + PluginManager
  host.cr               # abstract host (shared dispatch/bind logic)
  desktop_host.cr       # Linux desktop wiring (WebView + tray + loop)
  application.cr        # base class for user apps
  embed_directory.cr    # compile-time helper for Application#embed_directory
  js_facade_generator.cr # generates Positron.* JS runtime
  bindings_generator.cr # generates positron.d.ts from manifests
  dev/asset_server.cr   # dev-mode HTTP server + live reload
  packaging.cr          # .desktop / icons / AppDir / deb helpers
  cli.cr                # positron init/dev/build/doctor/package
  event_loop/linux.cr   # GTK main loop + Crystal fiber integration
  event_loop/macos.cr   # NSApp run loop + CFRunLoopTimer fiber tick
  event_loop/windows.cr # Win32 message pump + WM_TIMER fiber tick
  event_loop/android.cr # host-thread pump (drain queues + Fiber.yield)
  mobile/               # platform-pure mobile helpers (MessageQueue,
                        # AssetRouter) — headless-tested
  entry/android.cr      # host-thread boot + EntryAndroid registration
  adapters/linux/       # WebKitGTK (window API, devtools, drag&drop),
                        # AppIndicator, icon
  adapters/macos/       # WKWebView/NSWindow/NSStatusItem + the pure-
                        # Crystal ObjC runtime layer (objc.cr)
  adapters/windows/     # WebView2 via vendored webview.dll, Win32,
                        # tray, WebResourceRequested COM interception
  adapters/android/     # pure-Crystal JNI layer (jni.cr), LibShim
                        # bindings, WebViewPort over the Java bridge,
                        # the mobile Host routing shim events,
                        # sysports.cr (UserDirs override install)
  adapters/ios/         # WKWebView in a UIWindow through a UIKit-
                        # flavoured pure-Crystal ObjC runtime layer
                        # (objc.cr); tray is a no-op port; WKUIDelegate
                        # grants getUserMedia (works in the simulator
                        # with SimulatorCamera's injection dylib)
sysports/               # the SHARED OS-integration shard (in-repo,
                        # path dependency): headless desktop logic for
                        # user dirs, app config, shell open/reveal,
                        # connectivity walk, wake lock, haptics, badge,
                        # share, reduced-motion — extracted from
                        # egui.cr's SystemPorts; egui.cr consumes the
                        # same shard by path. RULE: stdlib / C-FFI /
                        # subprocess only — no ObjC (one-objc_msgSend
                        # rule), no JNI; repos install runners/hooks
                        # (Sysports::Network.use_wifi_classifier on
                        # macOS, UserDirs.use on Android). Specs run
                        # via `rake sysports_spec`.
android/                # APK pipeline: PositronActivity.java (WebView +
                        # PositronBridge executor), positron_shim.c (C
                        # seam: global refs, event queue, asset
                        # roundtrip), build_android.sh, manifest
ios/                    # iOS simulator pipeline: main.c (driver calling
                        # crystal_main_entry), Info.plist, build_ios.sh
                        # (cross-compile + link + bundle + simctl)
  plugins/              # clipboard, deep_links, dialogs, display,
                        # file_picker, filesystem, keyboard, lifecycle,
                        # logger, notifications, permissions,
                        # save_file_dialog, secure_storage, sqlite
                        # (opt-in), theme, window
spec/                   # headless specs for core components
examples/               # demo apps (each has frontend/ HTML/CSS/JS)
```

## Conventions

- **Linux, macOS (arm64) and Windows are the working platforms.** Linux
  is the reference platform. macOS: real WKWebView/NSWindow/NSStatusItem
  adapters (M5.1) and real plugin adapters (M5.3): notifications
  (`UNUserNotificationCenter` — see the header of
  `plugins/notifications/macos.cr`; bare dev binaries fall back to
  `osascript display notification` automatically), clipboard
  (NSPasteboard), dialogs (NSAlert), file_picker (NSOpenPanel),
  save_file_dialog (NSSavePanel), display (CoreGraphics C API) and
  theme (NSAppearance/NSColor/NSWorkspace). Windows (M5.2 stage 1:
  WebView2 window + JS bridge + event loop + tray + theme via the
  vendored `third_party/webview/webview.dll`, loaded at runtime — keep
  the DLL next to the exe or under `third_party/webview/`; stage 2:
  clipboard, dialogs, file picker, save dialog, notifications, display,
  preferences adapters; stage 3: POSIX-neutral plugins fixed — fs dirs
  (`APPDATA`/`LOCALAPPDATA`), deep_links single instance over AF_UNIX,
  secure_storage under `%APPDATA%`, SQLite via the system
  `winsqlite3.dll`).
- **Platform code stays behind ports.** Any GTK/WebKit call belongs in
  `src/positron/adapters/linux/`, `src/positron/event_loop/linux.cr` or
  `src/positron/plugins/*/linux.cr`. Any AppKit/WebKit/ObjC call belongs
  in `src/positron/adapters/macos/`, `src/positron/event_loop/macos.cr`
  or `src/positron/plugins/*/macos.cr`. Any Win32/WebView2 call belongs
  in `src/positron/adapters/windows/`,
  `src/positron/event_loop/windows.cr` or
  `src/positron/plugins/*/windows.cr`. Core files must stay
  platform-pure — future ports (M5.3, mobile) depend on that. The same
  rule applies to `sysports/` doubly: NO ObjC and NO JNI there either —
  desktop shell/network/wake_lock plugins delegate to the shard, mobile
  and macOS-ObjC surfaces live in `plugins/*/{android,ios,macos}.cr`
  and install the shard's runner hooks (the new plugins —
  shell/wake_lock/network/badge/haptics/share — follow the
  plugin+adapter+factory pattern; `Sysports::Network.use_wifi_classifier`
  is installed by the macOS network adapter through the ObjC layer).
- macOS ObjC bindings rules (`adapters/macos/objc.cr`): Crystal allows one
  `fun` declaration per C symbol program-wide, so there is exactly one
  fixed-arity `objc_msgSend` shape — go through `ObjC.send*` helpers,
  `ObjC.invoke_rect3` (NSRect-by-value), `ObjC.send_size` (NSSize-by-value)
  or `ObjC::Call` (NSInvocation: float args, 4+ args, struct returns).
  Never hand-roll another `objc_msgSend` declaration. NSInvocation cannot
  pass HFA struct *arguments* on arm64 — keep that in mind for new calls.
- **The audio/microphone plugins are opt-in like sqlite** (never
  require them from `src/positron.cr`): the app requires
  `positron/plugins/audio/runner` (which dispatches per target:
  `android_runner.cr` = Java MediaPlayer pool + AudioRecord ring over
  the bridge — no C in the APK; `minaudio_runner.cr` = vendored
  miniaudio on desktops and iOS) plus the plugin files. The shard's C
  builds on demand (exe/build-example / rake build:examples run
  `rake build` inside lib/minaudio on first use; CI has a dedicated
  step); the desktop link needs an ABSOLUTE `-L<root>/lib` (crystal's
  linker child has its own cwd). iOS: build_ios.sh compiles the
  per-target miniaudio object (`-x objective-c` — the Apple path
  pulls Foundation headers) and links it with CoreAudio/AudioToolbox/
  AVFoundation; its CRYSTAL_PATH must include `$ROOT/lib` now that
  the project has shard deps. The Sysports::Audio/Microphone ports
  stay headless in the shard — specs use fake runners and link no C.
  Windows audio: not wired yet (known gap).
- **The sysports Storage/FileImport ports stay headless in the
  shard**: real-path ops built in, SAF (content://) through an
  installable `Sysports::Storage::SafBridge` — the Android host
  installs the JNI-backed bridge (`adapters/android/sysports.cr`,
  tree* bridge methods on PositronBridge, base64 wire for reads/
  writes) plus the POSIX allowed-roots gate at boot. iOS/desktop:
  plain paths (content uris answer nil, like egui). `storage.
  pick_folder` is Android-only (SAF kind 3 on the bridge's safStart,
  channel-parked command handler — the dialogs `ask` pattern).
- Plugins expose a `manifest` (for JS facade / TypeScript bindings
  generation) and a `bind` method (for command registration). Both must
  stay in sync.
- `Plugin#on_ready(host)` is called by `DesktopHost#run` after the app's
  `on_ready`. Use it for adapter callbacks (e.g. notification clicks).
- The JS bridge envelope: `{"type":"command","id","name","args"}`.
  Responses go back via `window.__positronResolve(id, success, data, error)`.
- `Host#dispatch` is async by default: the handler runs in a fiber and
  the resolve is marshalled to the GUI thread; `Host#dispatch_now` is
  the synchronous variant for tests. Prefer `CommandResult.raw_json`
  to serialize a handler result exactly once. A crashing handler is
  caught: the JS promise resolves with `dispatch failed: …` instead of
  hanging, and the exception is logged.
- Logging: framework errors (dispatch crashes, EventBus handlers,
  plugin adapters, async_work/parallel_work blocks) always go to
  STDERR — `Application#run` installs
  `Host.install_default_log_backend` (an `Log::IOBackend` on STDERR at
  :info) which replaces the std default (STDOUT). On Android
  (`entry/android.cr`) the backend writes to logcat instead (tag
  "positron"), and it must be installed AFTER `__crystal_main` (Log's
  class-var initializers and the implicit require-time `Log.setup`
  only run there). async_work/parallel_work error contracts
  (`_async_error`/`_worker_error`/`_parallel_error` in task/job
  values) additionally Log the exception, so a dropped Task handle
  can't swallow a crash.
- Virtual HTTP envelope: `{"type":"http","id","method","path","body"}` —
  same `__positronResolve` handshake, routed through the app's
  `Router` (`Application#draw_routes`). 4xx/5xx are statuses inside a
  resolved `{status, body}` (fetch semantics), never rejections. New
  resource-style APIs go through the router; commands stay for
  imperative plugin calls and binary payloads.
- Streaming to the frontend goes through `Host#start_stream` /
  `Positron::Stream` (`src/positron/stream.cr`) — never a real server,
  port or websocket. The producer block runs in a background fiber,
  `#push`-es JSON-able chunks (each one `emit_to_js("stream.chunk")`),
  the route/command answers with `{stream: id}` and the JS facade
  (`Positron.stream.post/call/open`) buffers per id and replays on
  claim, so early chunks are not lost. Consumer-side cancel rides the
  `stream.cancel` command. No backpressure: high-frequency producers
  must coalesce chunks; binary/media-sized streams belong on the
  virtual HTTP host (pull model, cf. the camera plugin's
  `latest_frame`) instead of events.
- **Binary/media streaming goes through the custom URI scheme, not
  events**: a route/scheme handler returning
  `SchemeResponse.streaming(mime) { chunk }` is served incrementally
  with backpressure — the frontend consumes it with
  `fetch(...).body.getReader()` (or an MJPEG `<img>`), and the host
  produces the next chunk only after the WebView consumed the previous
  one (`SchemeSource#next_chunk` may block — it runs on a background
  fiber; `#cancelled?`/`#cancel` is the consumer-abort contract).
  Platform mechanics: WebKit `didReceiveData:` per chunk (macOS/iOS),
  a pipe + `GUnixInputStream` on WebKitGTK, a Java `InputStream` over
  the Android shim's bounded C queue (`positron_shim.c`, refcounted);
  **Windows buffers the body to completion inside a WebResourceRequested
  deferral** — the WebView2 response stream must be complete when the
  deferral completes, so infinite streams never complete there (known
  gap). Demo: `examples/scheme_stream`.
- **Never hand-roll `eval_js` strings to push events to the frontend** —
  use `Host#emit_to_js(event, payload)`.
- WebView permission requests (getUserMedia camera/microphone,
  geolocation, …) are granted by the host adapters (WebKitGTK
  `permission-request`, WebView2 `PermissionRequested` via the COM seam,
  WKUIDelegate `requestMediaCapturePermissionFor…` on macOS, Android
  `WebChromeClient.onPermissionRequest`) and broadcast as
  `permission.requested`. On macOS the OS-level TCC prompt additionally
  requires the app to run inside a bundle with the usage keys
  (`Packaging.info_plist` always includes them; wrap any binary with
  `scripts/create_bundle.sh <binary> [name]` — `rake build:examples`
  does it automatically for the camera example on macOS, and
  `rake build:camera_app` rebuilds it on demand — a bare binary
  inherits the terminal's TCC identity and the prompt never shows,
  and a native `camera.start` from one is killed outright by TCC's
  privacy-violation abort — `__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__`,
  no NSCameraUsageDescription).
  Keep the platforms in parity when touching permission handling.
- **Android threading rule**: the Crystal runtime lives on ONE native
  host thread (pthread created by `android/positron_shim.c`; boot in
  `entry/android.cr`). Native methods run on Java threads (UI, JS
  bridge, WebView IO) and must never touch Crystal — they only cache
  global refs and push copied C strings through the shim queue. All
  Crystal-side JNI calls (`adapters/android/jni.cr`) happen on the
  host thread; UI marshalling is done on the Java side
  (`activity.runOnUiThread` inside PositronBridge methods).
- **Android entry**: apps register `Positron::EntryAndroid.app(App)`
  at the toplevel under `flag?(:android)` instead of calling
  `Application#run` (the Activity shim owns the lifecycle).
- Examples use `embed_application_files(__DIR__, icon_path)` to bake
  HTML/CSS/JS and the icon into the binary at compile time. Media-heavy
  frontends need a secure context — serve them over a custom URI scheme
  instead (`embed_directory` + `webview.register_uri_scheme` +
  `load_url("app://…/application.html")`, see `examples/camera`);
  `load_html` pages have an opaque origin and expose no
  `navigator.mediaDevices`.
- `Application#embed_directory(dir)` bakes a whole tree (base64, binary-safe)
  — e.g. a built web app; `Application#embed_file(path)` bakes one file.
  Both take plain string literals (relative paths resolve from the
  compiler's working directory).
- `WebViewPort#register_uri_scheme(scheme) { |path| SchemeResponse? }` serves
  embedded trees from the host process (WebKitGTK: register_uri_scheme) —
  no local HTTP server needed. Call it before `create`.
- `WebViewConfig#close_to_tray` (default true): false makes the window close
  button quit the event loop instead of hiding to the tray.
- `Application#on_before_close` (default true): called on the GUI thread
  when the *user* closes the window; return false to veto. Wired by
  `DesktopHost` into `WebViewPort#before_close` (`#allow_close?`);
  `Host#stop` never consults it.
- `WebViewConfig#frameless` (Linux): undecorated window + CSS-drag —
  `--positron-drag: drag` on an element makes it a move handle,
  `no-drag` stops the ancestor walk; dblclick on a handle toggles
  maximize. Hit-test is a synchronous JSC eval in the button-press
  handler (`webkit_gtk.cr`, `draggable_at?`).
- Dev mode: `Application#serve_directory(dir)` serves the frontend from
  disk with live reload; `POSITRON_DEV=1` switches one binary between
  served and embedded assets (this is what `positron dev` sets).

## Known gaps (by design, not bugs)

- Windows: custom URI schemes are served over a virtual https host
  (`app://x` → `https://app.positron.local/x` via WebView2's
  WebResourceRequested interception); absolute `app://` URLs inside
  frontend assets do not resolve — use relative paths (the adapter
  rewrites `load_url`). Streaming scheme responses are buffered to
  completion inside a WebResourceRequested deferral (the WebView2
  response stream must be complete by then — no incremental bodies),
  so infinite streams (live MJPEG) never complete; finite ones work.
  Devtools via the window API raise
  (F12 works when running with `POSITRON_DEV=1`). Deep-link scheme
  *registration* (registry keys) is a packaging concern on Windows,
  like `.desktop` on Linux.
- Android: embedded assets are served over the same virtual https
  host as Windows (`https://app.positron.local/` via
  `shouldInterceptRequest`); absolute `app://` URLs inside frontend
  assets do not resolve — use relative paths. arm64-v8a only. Window
  management ops raise (window = Activity, configured by the
  manifest). secure_storage is not compiled (no OpenSSL in the APK —
  Keystore adapter is future work). Notification tap/action events
  only arrive while the host process lives (dynamically registered
  receiver). Under ndk_translation (arm64 app on an x86_64 emulator)
  the Boehm GC is disabled automatically before boot (guest roots are
  invisible to it).
- No `dnd.files` on macOS: WKWebView consumes file drops with no
  public hook.
- No iOS entry points (`src/positron/entry/` — only Android exists).
- Multi-window is intentionally out of scope.
- Many Tier-2+ plugins from `plugins.txt` are not yet implemented.
