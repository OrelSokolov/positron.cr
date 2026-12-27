# sysports — shared OS-integration ports

Headless, backend-agnostic system ports extracted from the egui.cr
`Egui::SystemPorts` desktop logic, reusable from any Crystal UI
framework (positron.cr's WebView host today, egui.cr later).

## Contract

- **Only stdlib / C-FFI / subprocess** — no sokol, no WebView, no ObjC
  runtime, no JNI. That keeps the shard compilable everywhere and free
  of the embedding framework's symbol conflicts (e.g. the one
  `objc_msgSend` declaration rule positron's ObjC layer has).
- **Installable runners/implementations** for surfaces the shard
  cannot reach itself: Android (JNI), iOS (ObjC), the macOS Wi-Fi
  classifier (CoreWLAN through the host's ObjC layer). The embedding
  framework wires its native adapters into the hooks; without them the
  ports answer their honest defaults (no-op / false / Unknown).
- **Fail-soft everywhere**: nil/false/defaults, never exceptions.

## Modules

| Module | What it does | Desktop implementation |
|---|---|---|
| `Sysports::UserDirs` | home/config/data/cache + named user dirs (DOCUMENTS, …) | XDG env + `xdg-user-dir`; Library layout; `%APPDATA%` + `SHGetKnownFolderPath` |
| `Sysports::AppConfig` | named JSON config files in the user config dir | `UserDirs` + `JSON::Serializable` |
| `Sysports::Shell` | open_url / reveal / open_path | `xdg-open` / `open` / `open -R` / `ShellExecuteW` |
| `Sysports::Network` | connectivity state (Offline/Wifi/Wired/Other/Unknown) | `getifaddrs` walk; `GetAdaptersAddresses` on Windows |
| `Sysports::WakeLock` | keep the display awake | IOPMAssertion (macOS); `SetThreadExecutionState` (Windows); org.freedesktop.ScreenSaver D-Bus (Linux) |
| `Sysports::Haptics` | vibration / tap styles | no-op (runner-installed on mobile) |
| `Sysports::Badge` | app icon count | no-op (runner-installed on macOS/iOS) |
| `Sysports::Share` | platform share sheet | unsupported (runner-installed; desktop fallback belongs to the host) |
| `Sysports::Motion` | `prefers-reduced-motion` | no-op (implementation-installed) |

## Using from positron.cr / egui.cr

```yaml
# shard.yml (positron.cr — in-repo path)
dependencies:
  sysports:
    path: sysports

# egui.cr — sibling checkout
dependencies:
  sysports:
    path: ../positron.cr/sysports
```

The repos keep their platform adapters (ObjC/JNI) in their own trees
and install runners where the shard has hooks. What changes rarely —
the platform mapping, the subprocess incantations, the getifaddrs
walk — lives here exactly once.
