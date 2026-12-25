# Keyboard configuration and capture preferences

[Project](../README.md) · [Developer guide](README.md)

## Capture mode preferences

The capture toolbar saves the selected region, timer, and Instant Capture separately for Snapshot and Screen Recording. Scrolling applies only to the current overlay. The next ordinary launch restores the last Area, Window, or Fullscreen snapshot selection, defaulting to Area. The timer defaults to off. Freeze Display applies to still snapshots with the timer off. Karuto updates the backdrop in place when switching between frozen and live content.

## Command registry

`ShortcutAction` is the single registry for stable action IDs, titles, scope, and default bindings. `ShortcutBinding` stores a physical key code and normalized Command/Control/Option/Shift flags. Labels use the active keyboard layout. Return and keypad Enter are normalized to the same configurable binding; repeat and modifier-only events cannot trigger actions.

| Command group | Actions | Assigned defaults |
| --- | --- | --- |
| Registered with macOS | Open toolbar, Open with Last Selection, open Area, Window, Fullscreen, Scrolling, or Screen Recording, previous area, restore last capture, stop capture | Open toolbar: Control–Shift–2 |
| Karuto active, including overlay | Preferences, keyboard shortcuts, close Preferences, quit | Command–comma, Command–Option–comma, Command–W, Command–Q |
| Capture selection | Confirm, cancel, select last captured area, undo/redo annotation, Instant Capture, Freeze Display, OCR, capture mode, region, three-second timer toggle | Return, Escape, Command–R, Command–Z, Command–Shift–Z respectively for the first five actions |
| Capture regions | Area, Fullscreen, Window, Scrolling | 1, 2, 3, 4 |
| Capture toolbar | Move between groups or controls, activate the focused control | Up/Down, Left/Right, Space. Shift–Tab is an alternate for the previous group |
| Annotation text editor | Alignment, formatting, text editing, confirm, finish, insert line break | Command–Shift–L/E/R for alignment, Command–B/I/U for formatting, Return to confirm, Escape to finish, Shift–Return for a line break |
| Recognized text | Select all or copy selected text | Command–A, Command–C |
| Selection dimensions | Move between fields, apply, cancel | Tab, Shift–Tab, Return, Escape |
| Manual scrolling capture | Scroll up or down | Up, Down |

By default, `` ` `` switches between Snapshot and Screen Recording, **Tab** hides or shows the capture toolbar, and **O** toggles Recognize Text (OCR). The selection stays visible and adjustable while the toolbar is hidden. **Up** and **Down** move between toolbar groups and available dimension fields. **Left** and **Right** move within a group, and **Space** activates the focused control. **Tab** still moves between fields while editing dimensions.

With Instant Capture off, the overlay offers **Copy screenshot without saving** (Command–C) and **Save screenshot to the Save folder** (Command–S) for selected Area, Window, and Fullscreen snapshots. Both bindings can be changed or cleared. OCR and text fields keep their text-copy behavior.

Recording setup uses the configured confirm/cancel actions too. Native macOS menu navigation, text editing, file dialogs, and system shortcuts remain platform behavior; they are not additional Karuto bindings. Bare printable overlay keys do not interrupt typing dimensions. Global and application bindings require Command, Control, or Option to avoid intercepting ordinary typing.

## Persistence and validation

`KeymapConfiguration` is a versioned JSON value in UserDefaults (`keymap.v1`), keyed by action ID. Missing actions inherit their defaults, so new commands can be added without discarding existing assignments. Explicit unassignment is represented separately from a missing action. Existing legacy capture-shortcut choices migrate when no keymap is stored. Invalid persisted values fall back safely without crashing.

Search in **Settings → Keyboard Shortcuts** by command, group, or assigned keys. Queries such as `algn lft` match abbreviated names, and `cmd+w` matches bindings.

To use **Command–Shift–4** for **Open area capture**, first disable the matching macOS shortcut in **System Settings → Keyboard → Keyboard Shortcuts → Screenshots**, then record it in Karuto. Both the first-launch guide and **Settings → Keyboard Shortcuts** link to macOS Keyboard settings.

The same key combination can be reused across compatible contexts. When both actions apply, the more specific one wins; focused editors get first chance. Karuto rejects duplicates within a context and some overlapping assignments between contexts. `KeymapController` validates proposed changes, acquires new global registrations, then commits the configuration and updates UI/menu labels. `GlobalShortcut` retains unchanged registrations and rolls back newly acquired registrations if any addition fails. A failed edit does not overwrite saved bindings. Global registration failure can be repaired through the GUI without restarting.

## Recording and dispatch

The Preferences editor temporarily unregisters global hotkeys while recording a replacement, allowing an existing global chord to be recorded. Its event monitor consumes input before normal app dispatch. A visible Cancel Recording button allows Escape itself to be assigned. Leaving the section, closing the window, or losing focus ends recording and restores registrations; restoration errors are reported.

Carbon dispatches registered hotkeys. Karuto updates registrations as capture starts and ends so the same keys can work in the overlay. The application and overlay monitors handle local shortcuts and avoid duplicate dispatch. Native popup menus own their keys while tracking; recording setup owns confirm/cancel while modal. The menus and buttons remain usable if all bindings are cleared.

## Adding a command

Add a stable `ShortcutAction` case with metadata and a default (usually unassigned), then add its dispatch implementation in the owner of its scope. The GUI enumerates the registry, and persistence/conflict checks use it directly. Do not add independent key-code checks or button/menu key equivalents outside this registry. Add behavior coverage for the action and any new context restrictions.
