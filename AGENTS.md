# Bespoke — agent notes

After any Release rebuild that should reach Finder, Spotlight, login, or the running process, run:

```sh
./Scripts/install-local.sh
```

Then open `/Applications/Bespoke.app` (or `open -a Bespoke`).

`xcodebuild` only writes `build/DerivedData/Build/Products/Release/Bespoke.app`. Login items and Spotlight keep `/Applications/Bespoke.app`. Gabriel authorized that install; the Jev PreToolUse gate allows this workspace script as a single command.

Do not ask Gabriel to run the script.
