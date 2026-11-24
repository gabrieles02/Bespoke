# Bespoke

A tiny native macOS accessory: remap the MacBook function-row keys, activate
the window under the cursor, pick how fast Spaces switch, and drive the
brightness of the display under the cursor. No Dock icon, no menu bar icon.
Open it from Spotlight or `/Applications` for settings; close the window and
it stays running.

- **Function row** — Spotlight (F4), Dictation (F5), and DND (F6) each map to a
  keyboard shortcut or a Shortcuts.app shortcut, or stay native.
- **External brightness** — optional. MacBook brightness keys change the panel under the cursor when this is on.
  The built-in display stays with macOS; an external that speaks DDC/CI (the
  Lenovo Q27q-10 over USB-C/DisplayPort does) is written directly. No extra HUD.
- **Activate window on hover** — optional, with a 0–1000 ms delay.
- **Use Fn as Control** — optional. Pick apps by icon (Minecraft, Prism Launcher, or anything else). While one of those is frontmost, including a Java game it launched, Fn holds Left Control. ⌘Fn is real Fn, so ⌘Fn+F3 is F3. Off in every other app.
- **Space switching speed** — Instant through Native (passthrough).
- **Launch at login** — SMAppService. Accessibility is required for remaps,
  hover, swipes, and brightness keys.

On first launch it can inherit SpaceGlide's speed slider.

## Building

You need Xcode 26+ and a stable self-signed identity so macOS keeps the
Accessibility grant across rebuilds. `project.yml` names the identity currently
on this machine.

```sh
xcodegen generate
./Scripts/install-local.sh
```

Open Bespoke from Spotlight to change settings. Grant Accessibility when
prompted — a new bundle id needs that grant once.

## Why Swift, not C

A pure-C daemon can't show a native settings window, and Carbon hotkeys /
`SMAppService` login items / Accessibility prompts are all AppKit-level APIs.
Swift with pure AppKit (no SwiftUI) is the lightest shape that does the whole
job in one small binary.
