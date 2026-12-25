![Karuto](assets/screenshots/japandi/header.png)

# Karuto

Karuto is a lightweight, local-first utility for screenshots, screen recording, and scrolling capture on macOS and Linux (Wayland). No browser extension or cloud account is required. The features and shortcuts below describe the macOS app.

**Alpha.** Karuto is under active development. See the [changelog](CHANGELOG.md) for release notes.

## Installation

**Windows is not supported.**

### macOS

Karuto targets **macOS 15 or later**. To build the macOS alpha with Homebrew, you need a Mac that can run the **macOS 27 SDK** toolchain. Xcode 27 requires Apple Silicon and macOS Tahoe 26.6 or later. With that toolchain selected, run:

```sh
brew install --formula rayhagimoto/karuto/karuto
open "$(brew --prefix rayhagimoto/karuto/karuto)/libexec/Karuto.app"
```

Homebrew builds and signs the app ad hoc on your Mac. After an upgrade or rebuild, macOS may ask you to grant capture permissions again. See [build and setup](#build-and-set-up-on-macos) for manual build instructions and first-launch permissions.

### Linux (Wayland)

Karuto was developed on Omarchy (Hyprland). Display and area capture have also been tested on Sway. Compatibility with Ubuntu’s default GNOME Wayland session is unverified.

**Homebrew preview (x86-64).** With Homebrew installed, first install `grim` and `xdg-utils` using your distribution’s package manager (`sudo apt install grim xdg-utils` on Ubuntu). You also need a working Vulkan driver.

```sh
brew install --formula rayhagimoto/karuto/karuto
karuto --version
karuto capture
```

Homebrew builds the [Linux 0.2.4 release](https://github.com/rayhagimoto/karuto/releases/tag/linux-v0.2.4) from source. Run `karuto configure --auto` in your Wayland desktop session to set up Ctrl+Shift+4, and use `karuto update` for future upgrades. See the [Karuto tap](https://github.com/rayhagimoto/homebrew-karuto) for optional dependencies and launcher setup.

**Arch Linux.** Download the package from the [Linux 0.2.0 release](https://github.com/rayhagimoto/karuto/releases/tag/linux-v0.2.0) and run:

```sh
sudo pacman -U ./karuto-0.2.0-1-x86_64.pkg.tar.zst
karuto capture
```

For other distributions, see the [Linux guide](linux/README.md).

## Features

### Select and capture

Press **Control–Shift–2** to open the toolbar. Capture a window or display, drag out an area, or click a suggested window outline. After you release the mouse, the selection shows its width and height in points. Click either value to resize precisely.

![Karuto’s capture toolbar below a selection of a paper lantern and oak bench](assets/screenshots/japandi/capture-toolbar-light.png)

The translucent toolbar groups Snapshot and Screen Recording, capture regions, and tools. Choose Area, Fullscreen, Window, or Scrolling with the region icons. Press **Command–R** to select the last captured rectangle for adjustment. The clock opens the timer, the gear opens Capture options, and the × cancels capture. Hover over any icon to see its name.

Press `` ` `` to switch between Snapshot and Screen Recording. Karuto keeps your selected area when you switch modes or choose Scrolling. Press **Tab** to hide or show the capture toolbar while keeping the selection visible and adjustable. Use **Up** and **Down** to move between toolbar groups and available dimension fields. Use **Left** and **Right** to move within a group and **Space** to activate the focused control. Drag anywhere on the toolbar to reposition it.

Open the gear menu and drag **Toolbar size** to resize the capture toolbar. The slider snaps to nine logarithmic stops from ¼× to 4×, including one between each pair of labeled marks. The center mark restores 1×.

![Capture options with the Toolbar size slider set to 1.41× at the smaller tick between 1× and 2×](assets/screenshots/japandi/toolbar-size-slider.png)

Press **Return** to confirm a selection. The gear menu also offers **Capture**, **Continue**, or **Copy All Text** when the corresponding action is available. Change or clear shortcuts in **Settings → Keyboard Shortcuts**.

| In the Area overlay | Default shortcut |
| --- | --- |
| Copy the annotated PNG to the clipboard without saving a file | **Command–C** |
| Save the PNG to the configured Save folder | **Command–S** |
| Capture using your usual save and clipboard preferences | **Return** |
| Select the last captured rectangle for adjustment | **Command–R** |

Copy and Save are available with Instant Capture off. Turn **Instant Capture** on to capture on mouse release, or choose **Annotate after selection** in Capture options to keep one selection open for markup. Choose **Freeze Display** to select from a still frame. Snapshot and Screen Recording remember their own region and timer. Scrolling is temporary. The next ordinary capture opens the last regular snapshot region, or Area by default. In **Settings → Keyboard Shortcuts**, assign shortcuts to open Area, Window, Fullscreen, Scrolling, or Screen Recording directly. **Capture Previous Area** can also be assigned a global shortcut to repeat a capture directly.

**Open with Last Selection** reopens the last finished area for editing, even if you closed it without capturing. Karuto remembers the selection bounds across launches, not the image or annotations. Reopening the selection doesn't trigger capture. If no valid area is available, the overlay opens normally. This action has no default shortcut.

For untimed snapshots, Karuto keeps the pointer over the original app while its crosshair moves. This preserves hover effects with either live or frozen selection when macOS allows Karuto to intercept input and hide the system pointer in the background. Confirm with your capture shortcut, Instant Capture, or the annotation palette’s checkmark. Native menus, text editing, and dimension fields return pointer control to the overlay.

### Annotate before capture

Draw with the pen, highlighter, arrow, rectangle, or ellipse. Use numbered circles to mark steps and Mosaic to pixelate detail. With the Text tool, click to place a text box or drag to size it before typing. Move a finished box by dragging it, resize it with a handle, or double-click to edit it. **Command–B**, **Command–I**, and **Command–U** toggle bold, italic, and underline. Use **⌘⇧L**, **⌘⇧E**, or **⌘⇧R** to align the box left, center, or right. Hover over a formatting control to see its current shortcut. Configure text shortcuts in **Settings → Keyboard Shortcuts → Annotation text editor**. **Escape** finishes text editing and leaves the box selected. **Shift–Return** inserts a line break. Undo and redo with **Command–Z** and **Command–Shift–Z**.

![Area selection with annotations over the lantern and bench illustration](assets/screenshots/japandi/area-annotations.png)

Click the sliders icon beside the checkmark to open **Annotation palette size**. It uses the same nine stops. Karuto remembers the palette and capture toolbar sizes separately.

![Annotation palette with its own size slider open at 1.41×](assets/screenshots/japandi/annotation-palette-size.png)

### Copy text directly from the screen

Press **O** to toggle Live Text in an area, window, or display. Press **Command–C** to copy a selected passage. Requires a Mac with Live Text support.

https://github.com/user-attachments/assets/ef7beda8-d20b-40f8-a558-3327fbaeefd0

### Capture a scrolling page

Keep the target window visible and frontmost. Automatic scrolling and pane suggestions require macOS Accessibility access. In manual mode, scroll with your trackpad, mouse wheel, or **Up** and **Down**. If Karuto can’t verify a single moving pane, choose **Adjust Area**.

https://github.com/user-attachments/assets/9ab7ea6e-74d3-46d2-ad8a-b6c2465fb1ca

### Record the screen

Record an area, window, or display at native resolution to H.264 MP4. Choose **30, 60, or 120 fps** and a target video bitrate of **Low (4 Mbps)**, **Default (8 Mbps)**, or **High (20 Mbps)**. At 8 Mbps, a minute of video is roughly 60 MB before audio. Choose the pointer, system audio, and your Mac’s default microphone independently. Completed recordings go to the Save folder.

For targets over 4096 pixels on either side, select a smaller area.

The red outline marks what Karuto is recording and follows the selected window when it moves or resizes. Use the recording controls to toggle the pointer, microphone, and system audio while recording. You can open the capture toolbar to take a screenshot during a recording.

https://github.com/user-attachments/assets/395b37ca-d214-4ecc-9f7d-9e13b5813a13

### Use the capture preview

Copy, save, reveal, or trash a screenshot from its corner preview. Drag a capture into another app or open a recording in your default player. Settings control how long previews stay visible, whether screenshots and scrolling screenshots save automatically, and whether they copy to the clipboard. Scrolling screenshots save automatically by default.

https://github.com/user-attachments/assets/36a4f7fd-deed-460e-adc7-7f7c3f5a9443

### Customize Karuto

Choose an appearance and app icon, and configure launch at login. Search by action name or key combination in **Settings → Keyboard Shortcuts**, then assign or clear a shortcut. The same key combination can do different things depending on what you're doing. If both actions apply, the more specific one wins. **Settings → Setup** links directly to the macOS permissions Karuto uses. Capture, text recognition, and stitching run locally.

| Appearance | Keyboard shortcuts |
| --- | --- |
| [![Appearance settings for the app and its icon](assets/screenshots/japandi/settings-appearance-current.png)](assets/screenshots/japandi/settings-appearance-current.png) | [![Settings for recording and clearing Karuto’s keyboard shortcuts](assets/screenshots/japandi/settings-shortcuts-current.png)](assets/screenshots/japandi/settings-shortcuts-current.png) |

## Credits

Thanks to Alejandro Sirgo Rica and the contributors who build and maintain [Flameshot](https://github.com/flameshot-org/flameshot). Its capture overlay inspired Karuto’s annotation palette, mosaic tool, and shortcuts for copying or saving a selection.

Karuto’s numbered-circle tool adapts the circle and pointer geometry from Flameshot’s [CircleCountTool](https://github.com/flameshot-org/flameshot/blob/dcc3bd3175495e04832c4aac0868f1dd15aba2ca/src/tools/circlecount/circlecounttool.cpp). The app includes the [attribution notice](Resources/Licenses/Flameshot.txt) and [GPL license](Resources/Licenses/Flameshot-GPL-3.0.txt).

The Karuto icon and wordmark were generated independently with ChatGPT, without using external artwork as a reference.

## License

You may use Karuto at home or at work, modify it, and redistribute it under the [GNU General Public License](LICENSE), version 3 or, at your option, any later version (`GPL-3.0-or-later`). You may give away or sell copies. If you distribute a compiled app, you must make its corresponding source, including any changes you made, available to recipients under the GPL.

Karuto is provided as-is, without warranty to the extent permitted by law. Support, updates, and review of contributions are at the maintainers’ discretion.

## Build and set up on macOS

Build Karuto locally from source. The build requires Xcode or Command Line Tools with the **macOS 27 SDK**, a Rust toolchain with Cargo, and `librsvg` (`rsvg-convert`). The app targets **macOS 15 or later**. Clone the repository and run the build:

```sh
git clone https://github.com/rayhagimoto/karuto.git
cd karuto
KARUTO_SIGN_IDENTITY=- bash scripts/build.sh
open dist/Karuto.app
```

To build a specific release, use the clone command on its GitHub release page. The command above uses ad-hoc signing and works without an Apple Developer account. If you already have one Apple Development certificate, run `bash scripts/build.sh` to use it. If you have multiple certificates, set `KARUTO_SIGN_IDENTITY` to the SHA-1 fingerprint of the one you use for Karuto.

Use a consistent signing identity across builds to retain screen recording permissions. macOS may ask for permission again after an ad-hoc rebuild.

Karuto has a new app identity, so settings and privacy grants from earlier builds do not carry over automatically.

When prompted, allow the app under **System Settings → Privacy & Security → Screen & System Audio Recording**. Restart it if macOS requests it. Microphone permission is requested only when microphone recording is selected. If migrating from an older ad-hoc build, you may need to remove its old permission entry and grant access again.

On first open, Karuto walks through screen access, optional Accessibility and Microphone access, and screenshot shortcuts. Resume a deferred guide from **Settings → Setup**, which also links to each permission and macOS Login Items. Screen access is required for capture. Accessibility enables automatic scrolling and pane suggestions. Karuto starts quietly at login. Keep the app in a stable location after enabling **Launch at login**.

## Getting started

1. Open the app; it stays in the menu bar. Use **Control–Shift–2** or choose **Open Capture Toolbar** from its menu bar menu. Drag anywhere on the toolbar to reposition it.
2. Choose **Area**, then drag over the screen. Release to adjust or annotate the selection. For an exact size, click the width or height at the edge of the rectangle. Values are in points. **Tab** moves between the fields and **Return** applies the edit. Press **Return** outside the fields to capture. With Instant Capture enabled, choose **Annotate after selection** in the gear menu before you drag.
3. Use the toolbar options menu to change Instant Capture or Freeze Display for the current session. Set defaults in Preferences.
4. Open Preferences with **Command–comma**, or Keyboard Shortcuts with **Command–Option–comma**. These shortcuts are configurable. Press **Escape** to reset an active drag or an adjustable area selection; press it again with no selection to close capture. The on-screen Cancel button closes capture directly.

## Alpha limitations

Scrolling capture stitches visible rendered pixels; it cannot capture content that has not loaded or rendered. Accessibility suggestions depend on what the target app exposes and can be broader than the intended pane. Motion verification handles stationary outer edges, but animations, multiple independently moving regions, repeated patterns, and fast scrolling can require a smaller selection. If no additional content is stitched, Karuto reports it rather than saving a single viewport as a scrolling capture. Freeze captures the earliest frames returned after macOS permission and display discovery, rather than an exact keypress timestamp. Frozen window captures include anything covering the visible window; recording, scrolling capture, and the timer remain live.

The annotation palette applies to Area snapshots. Mosaic pixelates image detail. Live and delayed snapshots sample the screen at capture time, so moving content can differ from its mosaic preview.

GIF export, webcam overlays, recording pause/resume, and persistent capture history are not yet implemented.

## Command-line interface

Use `scripts/karuto` for noninteractive display and window discovery, scrolling-pane suggestions, screenshots, scrolling captures, and timed recordings. Output is JSON for agents. See the [CLI reference](docs/cli/README.md) for every command, permissions, coordinates, and examples.

## Development

Run the test suite with:

```sh
bash scripts/test.sh
```

See the [developer guide](docs/README.md) for the code organization and development workflow.

[Karuto’s GitHub releases](https://github.com/rayhagimoto/karuto/releases) point to tagged source and include local build instructions.
