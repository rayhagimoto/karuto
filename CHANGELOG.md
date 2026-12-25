# Changelog

## Unreleased

## 0.4.0 Alpha 2 · 2026-12-25

- The cursor shows the resize direction at selection edges and corners, and switches to a pan cursor when moving the selection.
- Reuse the same keyboard shortcut for different actions inside and outside the capture overlay.
- Assign a shortcut to **Open with Last Selection** to reopen the last finished area for editing without taking a capture. If no valid area is available, the overlay opens normally. No shortcut is assigned by default.

## 0.4.0 Alpha 1 · 2026-12-14

- Prevent tooltips from lingering over other apps when Karuto panels close. The capture shortcut remains visible in the menu bar menu.
- Request screen recording, accessibility, or microphone access when opening its privacy settings from Setup.

## Linux 0.2.4 · 2026-12-14

- A fixed footer outside the scrolling pane no longer causes a finished capture to be marked partial.

## Linux 0.2.3 · 2026-12-14

- Press Enter on a scrolling selection to start automatic capture without choosing a scrolling mode first.
- Scroll more quickly and retry brief redraws before advancing. Preserve the full selected width when repeated terminal text moves consistently with the rest of the capture.
- If automatic capture cannot continue, resume manually, save the verified portion, or discard it.

## Linux 0.2.2 · 2026-12-14

- On Linux, run `karuto update` to refresh Homebrew and upgrade a Karuto installation from the project tap.
- Run `karuto configure --auto` to set up Ctrl+Shift+4 on Hyprland or GNOME Wayland. GNOME capture remains unverified.
- Click outside an active text edit to commit it and show the move and resize handles. Click blank space again or press Escape to deselect it.

## 0.3.0 Alpha 1 · 2026-12-12

### Recording

- Record at native resolution with Low (4 Mbps), Default (8 Mbps), and High (20 Mbps) video bitrate presets. Both Settings and recording setup show the target bitrate for each preset.
- Show or hide the pointer while recording. Microphone capture uses the Mac’s default input.
- CLI recordings use native resolution and accept a target video bitrate such as `--bitrate 8M`.

### Capture and setup

- Walk through screen access, optional permissions, and shortcuts on first launch. Resume the guide in Settings → Setup.
- Keep the source window’s hover state during capture with a single Karuto crosshair.
- Click outside an edited text box to switch to move mode. Click away again or press Escape to deselect it. Double-click to add another text box while one is selected.
- Light appearance uses a warm cream color.

## Linux 0.2.0 · 2026-12-08

- Start recordings at native resolution by default and export constant-rate 30, 60, or 120 fps MP4s.
- Cycle through Balanced, Larger file, Native, and Smaller file recording quality. Balanced is the default.
- Control system audio, microphone, and cursor from a themed recording bar centered near the selection.
- Preview screenshots and recordings in the same card, with video thumbnails and a Trash action for saved captures.
- See keyboard shortcuts on the capture toolbar.

## 0.2.0 Alpha 1 · 2026-12-03

### Recording

- See a visible outline around the recording target. Window recording follows the selected window as it moves or resizes.
- Take screenshots while a recording is running.
- Mute or unmute the microphone and system audio independently from the recording overlay.

### Capture and editing

- Reuse your selection when switching between snapshots, screen recording, and scrolling capture.
- Press backtick to switch between Snapshot and Screen Recording. Press Tab to show or hide the toolbar while keeping the selection visible.
- Drag out a text box before typing. Text starts in regular weight and supports formatting and alignment shortcuts. Hover over a formatting control to see its assigned shortcut.
- Find, reassign, or clear app shortcuts in Settings → Keyboard Shortcuts.

### Fixes and polish

- Fixed the annotation palette’s settings menu and kept the overlay visible through selection changes.
- Updated control accents, Settings dropdown arrows, and capture guides to match the grayscale theme.
