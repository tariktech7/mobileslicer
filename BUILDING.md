# Building MobileSlicer

Everything is built on Linux, including the iPhone app. It works on Ubuntu 24.04, also inside WSL on Windows. Building on a Mac is untested.

Run all commands in the root folder of this repository, as a normal user and not as root. Avoid spaces in the engine folder.

## What you need

- `sudo apt install build-essential clang cmake curl git unzip zip python3 autoconf automake libtool pkg-config libgl1-mesa-dev libegl1-mesa-dev libcurl4-openssl-dev`
- [Swift](https://www.swift.org/install/linux/) 6.4, installed with swiftly
- the iOS SDK from Xcode as a Swift SDK called `darwin`. [xtool](https://github.com/xtool-org/xtool) creates it from an Xcode download with your own Apple account. We can't share it, it belongs to Apple.
- about 8 GB of memory and 30 GB of free space

| Variable | Default |
|---|---|
| `MS_ENGINE_ROOT` | `~/mobileslicer/engine-build`, all sources and build results of the engine |
| `MS_SWIFT_TOOLCHAIN` | `~/.local/share/swiftly/toolchains/6.4.0/usr/bin` |
| `MS_DARWIN_SDK_BUNDLE` | `~/.swiftpm/swift-sdks/darwin.artifactbundle` |
| `JOBS` | number of parallel jobs. Use 2 if memory runs out |

## Only the app or the printer connection

You don't need the engine for this. Both scripts run the tests and compile for iOS.

```
bash app/check.sh
bash PrinterKit/check.sh
```

## Everything

All engine steps were run from an empty folder on Ubuntu 24.04 in December 2026. That took about two and a half hours with four jobs. Please open an issue if a step fails for you.

```
bash engine/build.sh all           # sources, libraries and libslic3r for iOS and Linux
bash engine/build-core-linux.sh    # Orca core for tests on Linux
bash engine/build-core-ios.sh      # Orca core for iPhone and iPad
bash engine/package-ios-dist.sh    # collects libraries and resources
bash app/build-ipa.sh              # unsigned app file
```

The app file is `~/.cache/mobileslicer-kern/MobileSlicer-unsigned.ipa`. Install it with AltStore or SideStore, which sign it with your Apple ID.

## Test against the Orca engine on Linux

Rebuild the Linux core after changing patches. If you have more than one build, point `MS_CORE_BUILD_DIR` at the matching Linux build directory containing `liborcacore.a`. Run the following tests in sequence because they share a test harness.

```bash
set -e
bash app/check-core.sh
bash app/check-editor.sh
for body in copies safety dialogs formats; do
    MS_BODY="$body-core-body.swift" bash app/check-editor.sh
done
bash app/check-first-run.sh
bash app/check-preview.sh
```

These tests generate sample models locally. They check slicing, exported print files, editing, saving, import and the 3D preview. Testing the SwiftUI screens and printing on a real machine are separate steps.

Details about the engine, in German: [engine/README.md](engine/README.md).
