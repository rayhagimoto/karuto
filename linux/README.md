# Karuto for Omarchy

The native Rust application uses Rune for the selection overlay and controls. It reads the active Omarchy palette. The macOS source and its visual references remain in the parent repository.

## Build and run

From the repository root on Arch Linux, use a current Rust toolchain and the build/runtime dependencies listed in [PKGBUILD](PKGBUILD). The first build fetches a pinned Rune revision and its Rust dependencies.

```sh
cargo build --release --locked --manifest-path linux/Cargo.toml
linux/target/release/karuto capture
```

For an Arch package, run `makepkg -s` from `linux/`. Installing the package supplies the `karuto` command and a launcher entry. Desktop shortcuts can invoke `karuto capture`, `karuto previous-area` and `karuto stop`. For an already-built local archive, install it with `sudo pacman -U ./dist/karuto-0.2.0-1-x86_64.pkg.tar.zst` from the repository root. Run `karuto --version` to check the installed version.

To open the picker with **Ctrl+Shift+4**, choose the binding for the active Hyprland configuration. On Omarchy with Lua, add the following line to `~/.config/hypr/bindings.lua`.

```lua
o.bind("CTRL + SHIFT + 4", "Karuto capture", "karuto capture")
```

On a Hyprland session using hyprlang, the equivalent line in `~/.config/hypr/bindings.conf` uses the following syntax.

```ini
bindd = CTRL SHIFT, 4, Karuto capture, exec, karuto capture
```

After saving, run `hyprctl reload` and check `hyprctl configerrors`.

## Use the picker

Drag to select an area, release to adjust it, and press Return to confirm. Use the toolbar for display, window and scrolling targets or switch to Record. Tab hides or shows the toolbar. Escape unwinds the active selection. The × closes the picker. Use the gear menu to choose Freeze Display. With Freeze enabled and the timer off, selection uses a frame captured before the overlay opens. Live capture samples the scene when you confirm.

```sh
karuto capture area
karuto capture record
karuto settings
karuto list displays
karuto help
```

The CLI uses global logical coordinates with the origin at the top left. Use display names and current window IDs from `karuto list displays` and `karuto list windows`. A screenshot writes to an explicit, new output path.

```sh
karuto screenshot --display DP-1 --output /tmp/karuto-display.png
karuto screenshot --area DP-1 10 10 200 100 --output /tmp/karuto-area.png
```

## Verify a build

```sh
cargo test --locked --manifest-path linux/Cargo.toml
cargo test --locked --manifest-path stitcher/Cargo.toml
KARUTO_TEST_RECORDING=1 bash linux/tests/smoke-wayland.sh "$PWD/linux/target/release/karuto"
```

The Wayland smoke test uses an isolated two-output Sway compositor and checks rendered pixels. Run it in an environment that permits local Wayland sockets, with the tools listed in the script. The [port plan](../docs/linux-port.md) documents the source behavior and the next-session GPUI comparison.

## Desktop controls and current coverage

`karuto tray` starts the optional status-menu process. `karuto shortcuts` opens the searchable key reference. `karuto previous-area` reuses the last rectangle, `karuto restore-last` opens the latest preview and `karuto stop` finishes an active interactive recording or scrolling capture.

The tray and picker run separately. Quitting the picker releases its display-sized buffers. The picker uses the Omarchy palette from the XDG state directory on current installations and from the XDG config directory on older ones.

- Capture supports live and frozen PNG, staged annotations, local OCR, H.264 recordings and stitched scrolling PNGs. Linux runtime helpers and optional dependencies are listed in [PKGBUILD](PKGBUILD). See `karuto help record` and `karuto help scroll` for command options.
- Hyprland isolated-window capture requires a compositor window identifier accepted by `grim -T`. Display and area capture also work on the tested Sway setup. Permissions and capabilities depend on the compositor.
- Recordings default to native resolution and 30 fps. The MP4 uses the chosen 30, 60 or 120 fps cadence. The compositor and capture hardware determine how often the image can update within that cadence.
- The recording bar controls system audio, microphone and cursor while a capture is running. It sits above the selection when possible and moves outside the recorded pixels where space allows. In a single-display fullscreen capture, the bar appears at the top center of the recording. Interactive recordings use the software capture path for live cursor control.
- The shortcut reference and compositor bindings provide keyboard access. In-app global shortcut remapping, AT-SPI scrolling-pane suggestions, preview drag-out and stacked preview cards remain on the port roadmap.

The [backend smoke test](tests/smoke-backend.sh) covers capture and recording on a private compositor. The [overlay smoke test](tests/smoke-wayland.sh) checks the final pixels after interactive selection and verifies the toolbar can sit above a desktop panel.
