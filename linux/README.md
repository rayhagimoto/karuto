# Karuto for Omarchy

The native Rust application uses Rune for the selection overlay and controls. It reads the active Omarchy palette. The macOS source and its visual references remain in the parent repository.

![Karuto on Linux with a selected area, resize handles, an annotation palette above it, and the capture toolbar below](assets/screenshots/area-picker.png)

## Build and run

From the repository root on Arch Linux, use a current Rust toolchain and the build/runtime dependencies listed in [PKGBUILD](PKGBUILD). The first build fetches a pinned Rune revision and its Rust dependencies.

```sh
cargo build --release --locked --manifest-path linux/Cargo.toml
linux/target/release/karuto capture
```

Build an Arch package with `makepkg -s` from `linux/`, or download the archive from the [Linux 0.2.0 release](https://github.com/rayhagimoto/karuto/releases/tag/linux-v0.2.0) and install it with `sudo pacman -U ./karuto-0.2.0-1-x86_64.pkg.tar.zst`. The package supplies the `karuto` command and a launcher entry. Desktop shortcuts can invoke `karuto capture`, `karuto previous-area` and `karuto stop`. Run `karuto --version` to check the installed version.

For a Homebrew installation from the Karuto tap, run `karuto update` to upgrade through Brew. Restart any open Karuto processes afterward. For Arch packages and source builds, update using the same method you installed with.

Run `karuto configure --auto` from a terminal inside your Hyprland or GNOME Wayland session to set up **Ctrl+Shift+4**. This is an optional setup step after installation. On Hyprland, it adds the binding to the active Lua or hyprlang config and reloads it. If you use a custom config path or have both config formats, set `HYPRLAND_CONFIG` to the absolute path your session uses. On GNOME, it registers a custom shortcut in Settings. The GNOME capture overlay itself has not been verified.

To set up the shortcut manually on Omarchy with Lua, add the following line to `~/.config/hypr/bindings.lua`.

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

For a scrolling screenshot, press **4**, select one moving pane, and leave the pointer inside it. Press **Enter** to start automatic scrolling on Hyprland. Karuto stops when the pane stays still. Choose **Finish** to stop earlier.

If automatic scrolling pauses or is unavailable, choose **Scroll Manually**. Return to the last captured rows, then scroll down slowly. **Save Partial** keeps the verified portion. When the controls cannot fit outside your selection, pause for four seconds after adding content to finish manually, or run `karuto stop`.

Turn on **Freeze Display** before opening the picker to keep the pixels of a hovered tooltip or menu in the screenshot. In live mode, the Wayland compositor gives pointer focus to the picker while it accepts selection input, so the source app can drop its hover state. [Wayland relative pointer events](https://wayland.app/protocols/relative-pointer-unstable-v1) also follow pointer focus.

With the Text tool, click blank space to start a box when nothing is selected. Click outside an active edit to commit the text and show its move and resize handles. With those handles visible, click blank space or press Escape to deselect, or double-click blank space to create another box.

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

## Record and review

Recordings default to native resolution and 30 fps. The MP4 uses the chosen 30, 60 or 120 fps cadence. The compositor and capture hardware determine how often the image can update within that cadence.

Click the current value in the **Quality** row of recording setup or Settings to cycle through **Balanced**, **Larger file**, **Native**, and **Smaller file**. Balanced is the default. Native applies the least compression. All four choices keep the capture dimensions and frame rate. For CLI recordings, pass `--quality balanced`, `--quality larger-file`, `--quality native`, or `--quality smaller-file`.

The recording bar controls system audio, microphone and cursor while a capture is running. It sits above the selection when possible and moves outside the recorded pixels where space allows. In a single-display fullscreen capture, the bar appears at the top center of the recording. Interactive recordings use the software capture path for live cursor control.

![Live recording bar above the selected area with elapsed time, system audio, microphone, cursor, and stop controls](assets/screenshots/recording-controls.png)

The preview shows a frame from the recording. From there you can play the recording in your default player, show it in its folder, or move it to Trash.

![Saved recording preview showing the video thumbnail, dimensions, file size, duration, and Play and Trash controls](assets/screenshots/recording-preview.png)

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
- The shortcut reference and compositor bindings provide keyboard access. In-app global shortcut remapping, AT-SPI scrolling-pane suggestions, preview drag-out and stacked preview cards remain on the port roadmap.

The [backend smoke test](tests/smoke-backend.sh) covers capture and recording on a private compositor. The [overlay smoke test](tests/smoke-wayland.sh) checks the final pixels after interactive selection and verifies the toolbar can sit above a desktop panel.
