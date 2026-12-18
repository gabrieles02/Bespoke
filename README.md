# Bespoke

Bespoke is a native macOS utility built in pure Swift and AppKit. It runs in the background without a Dock icon and combines function-row remapping, trackpad gestures, window snapping, external display brightness, and menu bar system stats in one small app.

Open Bespoke from Spotlight or `/Applications` to change settings. Close the window and it keeps running.

## Requirements

- Apple Silicon Mac (M1 or newer)
- macOS 26 or later

This is a personal project built for current macOS and Apple Silicon hardware, so older macOS versions and Intel Macs are not supported.

## Features

- **Function row.** Remap Spotlight (F4), Dictation (F5), and Do Not Disturb (F6) to custom keyboard shortcuts or Apple Shortcuts workflows, or leave them native.
- **Space switching speed.** Control how fast macOS switches Spaces on three or four finger trackpad swipes, from Apple's native animation down to instant.
- **Trackpad edge sliders.** Slide one finger up or down inside the left or right edge strip of your trackpad to adjust brightness or volume. Resting palms, corner touches, and touches right after typing are ignored.
- **Titlebar window gestures.** Hover over any window's titlebar and use two fingers to maximize, snap halves, switch into quarters, thirds, or sixths, pinch to minimize or close, double-tap to restore, or move windows across displays and Spaces. Includes a customizable cancel timeout and per-gesture modifier keys.
- **Activate window on hover.** Automatically raise whichever window sits under your cursor after a configurable millisecond delay.
- **External display brightness.** Press your MacBook brightness keys to adjust whichever screen your cursor is currently on. This feature is not meant for Apple displays (such as Studio Display or Pro Display XDR, which already support native macOS brightness). It is built for third-party monitors connected over USB-C or DisplayPort that do not support native macOS brightness controls, where you would normally have to use the physical buttons on the monitor or install separate software. Bespoke writes brightness directly over DDC/CI while leaving built-in displays to macOS.
- **Menu bar and system stats.** Choose between a live battery indicator with charging time, a small Bespoke icon, or a hidden menu bar item. Click it to view Battery and Bluetooth, per-core CPU, thermals, GPU, Memory, Storage, and Network telemetry.
- **Updates and guides.** Includes interactive wireframe guides inside settings, an in-app changelog synced with GitHub Releases, and optional automatic update checks.

## Installing

1. Download the latest `Bespoke-*-arm64.dmg` (or `Bespoke-*-arm64.zip`) from [GitHub Releases](https://github.com/gabrieles02/Bespoke/releases).
2. Open the DMG and drag `Bespoke.app` into `Applications` (or unzip the archive and move `Bespoke.app` into `/Applications`).
3. **Approve the app on first launch.** Because Bespoke is open source and signed ad-hoc without a paid Apple Developer account, macOS Gatekeeper will block it on first open. Either:
   - Try opening `Bespoke.app`, then go to **System Settings > Privacy & Security** and click **Open Anyway**, or
   - Run this in Terminal:
     ```sh
     xattr -cr /Applications/Bespoke.app
     ```
4. **Grant system permissions.** On macOS 27 and later, open **System Settings > Privacy & Security > System & App Protection Override** (or **Accessibility** on macOS 26), add `Bespoke.app`, and choose **Override System Protections**.
   - **Why global access is required:** Choosing individual apps does not allow a global keyboard or trackpad event tap on macOS, so function-row remaps, Space switching, edge sliders, and titlebar gestures across all windows require **Override System Protections**. Bespoke is 100% open source and only connects to the network when checking GitHub Releases for updates or running the manual speed test.

## Building from source

Requires Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
./Scripts/install-local.sh
open -a Bespoke
```

Builds use ad-hoc signing (`-`) by default. If you rebuild locally often and want macOS to keep your Accessibility grant between builds, create a local self-signed Code Signing certificate in Keychain Access and pass it when building:

```sh
CODE_SIGN_IDENTITY="Bespoke Self-Signed" ./Scripts/install-local.sh
```

Run the logic test suite with:

```sh
./Scripts/run-tests.sh
```

## License

GNU General Public License v3.0 (GPL-3.0). See [LICENSE](LICENSE).
