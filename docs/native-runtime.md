# Native runtime and build checks

dclash uses the vendored Mihomo bridge in `core/` and the retained Rust IPC,
QuickJS and desktop plugins in `plugins/`. Upstream provenance and licenses are
recorded in `core/UPSTREAM.md` and `third_party/`.

On Windows, `path_provider` uses the executable's company and product names
to locate application data. Before opening any stores, the first non-preview
launch moves the previous installation's data to `%APPDATA%\dclash\dclash`
only if the old directory contains recognizable app data and the destination
does not exist. Existing installations are never merged.

On Linux, launching `dclash` after an in-place upgrade updates the executable
path in an existing, unmodified autostart entry. Custom entries are preserved.

## Build prerequisites

- Flutter 3.47.7 as pinned in CI and resolved application dependencies.
- Go 1.27 for the retained bridge and its Android gomobile binding.
- Rust 1.99.0. The Rust hook stages its crate under `.dart_tool/` and requests
  only the current target; it does not rewrite the checked-in toolchain file.
- Xcode and CocoaPods for macOS. The Xcode project targets macOS 12 or later;
  login items use ServiceManagement on macOS 13 or later.
- Android SDK 37 and the NDK selected in `android/gradle/libs.versions.toml`.
  CI uses JDK 21, Gradle 9.6.1 and Android Gradle Plugin 9.5.3. The project uses
  [built-in Kotlin](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-app-developers)
  with Kotlin 2.3.20 on the build classpath. Keep `android.newDsl=false` while
  Flutter 3.47.7 casts the application extension to `AbstractAppExtension`.
  Recheck this flag when updating Flutter. AGP still warns about the legacy
  DSL and variant APIs.

The Rust native hook supports Android ARM/ARM64/x64, macOS ARM64/x64, Windows
ARM64/x64, and Linux ARM64/x64. iOS is unsupported. Cargo uses the machine's
registry settings, so a first native build can download a large configured
registry index as well as crates.

To use a task-local Cargo cache and skip registry overrides inherited from
ancestor directories, the Rust hook supports an opt-in isolated working
directory. It leaves the user's Cargo configuration unchanged:

```sh
dart tool/build_macos.dart --isolated-cargo-home=.dart_tool/cargo-home --debug --dart-define=DC_PREVIEW=true
```

The wrapper passes `cargo_home` and `cargo_isolated` through a temporary
`.dart_tool/dclash_hook_overrides.json` file protected by a lock. Native hooks strip
arbitrary environment variables, including `CARGO_HOME`; setting it only on the
Flutter command does not configure the hook. Run this wrapper serially with
other Flutter commands, including `tool/test.dart`. The selected Cargo home may
contain a `config.toml` with the developer's registry choice.

The general entry point accepts a Flutter build target. The existing macOS
entry point remains compatible. For an Android ARM64 debug APK, including the
Flutter bundle and Rust native assets:

```sh
dart tool/build.dart apk --isolated-cargo-home=.dart_tool/cargo-home --debug --no-pub --target-platform=android-arm64 --split-per-abi
```

This only builds an APK; it does not install or run it.
`--split-per-abi` keeps the final APK limited to ARM64, including transitive
plugin libraries. A target-platform setting alone can retain other ABIs from
prebuilt plugin dependencies.

## macOS development bundle signing

The macOS build wrappers verify the final bundle with
`codesign --verify --deep --strict` after Flutter finishes. An incremental
Flutter build can update and sign `App.framework` or a native asset framework
while leaving Xcode's older outer resource seal in place. In that case, the
wrapper independently verifies the nested code, then reseals only an existing
ad hoc Debug app. It preserves the signing identifier, entitlements,
requirements, flags and runtime metadata, and checks the resulting identity
and entitlements against their original values. It does not re-sign nested
frameworks or use a distribution certificate. Other verification failures
remain errors.

The final macOS build exercised this repair and passed the full signature
check. To perform a read-only verification of an existing artifact:

```sh
dart tool/verify_macos_bundle.dart build/macos/Build/Products/Debug/dclash.app
```

## Android release signing

Release builds must use an explicit distribution keystore. Copy
`android/key.properties.example` to `android/key.properties` and fill in the
keystore values, or provide the equivalent `ANDROID_KEYSTORE_FILE`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`
environment variables in CI. A release build fails when these values are
missing; `-PallowDebugSigning=true` is available only for local, non-distributable
debug-signing checks.

## Commands

Run these from the application root:

```sh
flutter pub get
dart tool/build_core.dart
flutter build macos --debug --dart-define=DC_PREVIEW=true
dart tool/test.dart --no-pub test/core
dart analyze lib/platform lib/services/core_service.dart test/core
```

`tool/build_core.dart` is a direct Dart entry point so it can build the sidecar
before Flutter evaluates native hooks. `tool/test.dart` uses the same temporary
hook overrides to disable setup and Rust asset builds for unit and widget tests.
Run the test wrapper and Flutter builds serially in each checkout.

The Android native modules can be checked separately from the Flutter bundle:

```sh
gradle -p android :common:compileDebugKotlin :service:compileDebugKotlin :core:compileDebugKotlin -Ptarget-platform=android-arm64 --console=plain
```

This command builds the gomobile core binding. It does not by itself prove
that the complete APK, Flutter native assets, or application resources build.

The Android application Kotlin/Java and resource check, without a Flutter
bundle/native-assets build, is:

```sh
gradle -p android :app:compileDebugKotlin :app:compileDebugJavaWithJavac :app:processDebugResources -x :app:compileFlutterBuildDebug -Ptarget-platform=android-arm64 --console=plain
```

### Android listener startup

Both saved-state and Flutter starts wait for permission and service binding
before calling Go's `startListener`. A boolean `result: true` allows Kotlin to
publish a start timestamp. An error or invalid response triggers cleanup. The
`start` and `stop` replies include the command revision plus `started` or
`stopped` after the transition settles. Start failures return a code and
message to the waiting caller. A superseded permission prompt cannot restart
the service. A notification or tile stop sends a revision-tagged `stopped`
event with `requested: true`. Dart clears the desired running state without
scheduling recovery. VPN revocation reports `vpn_permission` and requires
manual approval on the next start. Only an unexpected disconnect reports
`process_exit` and enters bounded recovery. Network observers ignore queued
DNS updates once the corresponding service has stopped.
Dart rejects mismatched replies, ignores stale events and polls `getRunTime`
only for older hosts that return a boolean receipt.

The host tests cover permission denial, interrupted starts, malformed replies,
and a simulated port conflict followed by retry in proxy and TUN modes. The Go
test binds a local loopback port to exercise a real listener conflict.

```sh
(cd core && CGO_ENABLED=0 go test -run TestStartListener .)
gradle -p android :app:testDebugUnitTest -Ptarget-platform=android-arm64 -x :app:compileFlutterBuildDebug --console=plain
```

For an explicitly authorized sidecar smoke check on macOS:

```sh
python3 tool/smoke_core.py libclash/macos/DClashCore
```

This launches only the named task-built binary with a temporary private home
and IPC socket. It exercises version/init/setup/traffic/invalid-config/shutdown
RPC, never calls `startListener`, disables TUN, DNS, NTP and all inbound ports,
and checks the owned PID has no Internet sockets. Its cleanup addresses only
that child process. This does not test actual proxy or VPN traffic.

## Runtime boundaries

`CoreService.initialize()` does not load or start the core. Explicit connect
creates one lifecycle owner, a private generated configuration and one native
session. Desktop teardown addresses the owned process/session, and a failed
cleanup can be retried. Rust library initialization is shared by script
evaluation and IPC without starting a core process.

Android uses `com.cloudrift.dclash/service` and `com.cloudrift.dclash/core`, VPN
permission and native service state. Desktop IPC uses the DClash socket/pipe
namespace. macOS TUN requests administrator authorization for the owned core;
Linux/Windows TUN uses the DClash privileged helper with protocol, installation
path, binary hash and process ownership checks. Helper installation is an
explicit action and never occurs during initialization.

The macOS bundle embeds/signs `DClashCore` in `Contents/MacOS`. Linux CMake
installs the core, helper and manifest under the bundle library directory;
Windows installs them beside the runner. Linux/Windows packaging and runtime
behavior still need validation on their respective hosts.

`DC_PREVIEW=true` uses labeled fixtures and rejects core/network mutations.
Builds, analysis and isolated tests do not validate actual VPN consent, TUN
routes, privileged helper installation, login items, system proxy restoration,
or interaction with another installed proxy application. These require
separate acceptance checks on the target platforms.

## Regression checks

Run the deterministic tests and the local load benchmark separately when
comparing timings. The main suite also includes the load assertions.

```sh
flutter analyze --no-pub
dart tool/test.dart --no-pub --concurrency=2
dart tool/test.dart --no-pub -r expanded test/performance/runtime_load_test.dart
(cd core && CGO_ENABLED=0 go test -count=1 ./...)
```

The benchmark uses synthetic data, a warm-up and the median of nine runs.
It measures settings and empty profile index reads, 10,000 nodes shared by
four groups, sorting, 5,000 connections with unchanged and 10% changed rows,
and bursts of 100,000 logs. It checks ordering, totals, retention and
notification counts. RSS is sampled for the test process. Timings and RSS
are diagnostics and have no CI pass threshold.

A local macOS debug test run before and after the sort and timestamp changes
gave these medians in milliseconds. These numbers cover in-memory work and
local fixture reads. They exclude rendering, device startup and network I/O.

| Workload | Before | After |
| --- | ---: | ---: |
| Settings and empty profile index | 1.39 | 1.39 |
| Parse four groups with the same 10,000 nodes | 3.38 | 4.58 |
| Sort 10,000 nodes by name | 6.39 | 3.75 |
| Sort 10,000 nodes by delay | 7.99 | 3.62 |
| Refresh 5,000 unchanged connections | 7.73 | 3.19 |
| Refresh 5,000 connections with 10% turnover | 8.35 | 3.98 |
| Buffer 100,000 logs | 4.71 | 5.64 |

The unmodified group parsing and log paths showed run-to-run variation
(3.71 ms and 4.83 ms in a separate rerun). Each log burst kept only the
latest 1,000 entries and caused one publication. Sampled process RSS
reached 198 MiB before and 197 MiB after in the two runs above.

Use a disposable Android emulator with an isolated test profile, system
proxy disabled and a dedicated loopback port for the following checks.

- Start the listener, press Stop in the notification and verify the port
  stays closed past the retry window. Returning to the app must show a
  disconnected state.
- Deny VPN permission. The dialog must stay dismissed until an explicit
  retry. Revoke permission in Android settings and check the same behavior.
- Switch the emulator network and check the current service and listener.
  After a background process exit, reopen with auto-start enabled and
  verify the new listener.
- Export a synthetic backup through the system document picker. Validate
  the resulting ZIP and check that cancellation does not report success.

The quality workflow builds debug applications for Android ARM64, macOS,
Linux and Windows. Android verifies the APK signature and native libraries.
The macOS wrapper verifies the bundle signature and CI tests cold script
evaluation with the bundled QuickJS library. Linux checks that the
bundle contains the core, helper, manifest and Rust library.
