# README visual implementation plan

## Direction

Show Karuto in Light appearance on a wordless Japandi lookbook. Use warm paper (#F3EFE8), stone (#D8D1C7), charcoal (#2B2826), and pale oak. Use dusty mauve (#A58ABB) for the demo accents and select the closest available mauve in Karuto for markup. Keep the app's native interface, capture outline, state colors, and labels visible as rendered. Record the screen with the real Karuto recording pipeline.

Give the lookbook an ivory canvas and broad margins. Use a short charcoal bar and sets of thin, straight gray lines of varied lengths to imply typography. Create three readily distinguishable scenes with very simple flat shapes. The first shows a paper lantern and low oak bench, the second a ceramic vase with one branch, and the third a folded linen throw. Treat them as distinct sections in a long, single-column layout. Keep the icons and artwork muted, with enough static detail along the page to verify scroll stitching. Keep the OCR fixture separate and make its short materials list readable.

## Section and asset instructions

| README section | Asset | Capture instructions |
| --- | --- | --- |
| Header | `assets/screenshots/japandi/header.png` | Keep recognizable Karuto branding. Set it against warm paper with clean charcoal lettering and restrained framing. Use a wide crop that stays readable at mobile README widths. |
| Select and capture | `assets/screenshots/japandi/capture-toolbar-light.png` | This is the main product image. Select the lantern and bench illustration with two caption lines. Keep the full outline, its dimensions, and the compact Snapshot toolbar visible. Crop away the menu bar and unrelated desktop. |
| Select and capture | `assets/screenshots/japandi/toolbar-size-slider.png` | Use the same page and region. Open Capture options and show Toolbar size at 1.41× if it can be set reliably. Crop tight enough to read the slider while retaining the associated toolbar. |
| Annotate before capture | `assets/screenshots/japandi/area-annotations.png` | Annotate the lantern composition. Use spare mauve marks such as a numbered callout and ellipse. Show Mosaic or text formatting where it fits without obscuring the illustration. Describe only the visible tools in the alt text. |
| Annotate before capture | `assets/screenshots/japandi/annotation-palette-size.png` | Show the palette's own size menu in the same selection, with nearby controls visible. Keep any 1.41× claim consistent with the displayed value. |
| Copy text directly from the screen | `assets/screenshots/japandi/ocr-demo.mp4` | Frame the materials card and capture toolbar at its default position. Show the Area drag, selection border, and annotation palette. Click Recognize Text, double-click “Materials” to show the native word selection, then press Return. Verify both clipboard results. Ease the pointer between targets, show each press, and caption word selection and Copy All in the top right. |
| Capture a scrolling page | `assets/screenshots/japandi/scrolling-demo.mp4` | Open the lookbook without the recording query and select the moving area in Scrolling mode. Film Karuto’s live Automatic scrolling panel and verified pane outline through completion. End the demo with the PNG saved by that take. |
| Record the screen | `assets/screenshots/japandi/recording-demo.mp4` | Open on the native recording dialog with the Default 8 Mbps preset, 30 fps, and audio off. Film the live lookbook recording with a separate area capture so the red outline, timer, and Stop button remain visible. |
| Use the capture preview | `assets/screenshots/japandi/capture-preview-demo.mp4` | Start with the full staged desktop and a lookbook selection. Confirm the screenshot, let the native preview appear, then zoom in and animate the pointer over Copy, Save, Open in Finder, and Delete. |
| Customize Karuto | `assets/screenshots/japandi/settings-appearance-current.png` and `settings-shortcuts-current.png` | Show explicit Light appearance in the first window and representative shortcuts plus the macOS shortcut guidance in the second. Align their crop, margins, and scale. Keep tap targets and labels readable. |
| Installation and getting started | Existing feature visuals as references | Keep these steps text-first and link to the relevant feature sections where useful. Credits, License, Alpha limitations, CLI, and Development remain text-first. |

## Capture and integration

1. Build the worktree's complete app and verify the signing requirement and icon. Use the signed dev build and existing macOS capture authorization. Keep sample content local. Work with a single controlled desktop surface and capture only the staged window or its documented region.
2. Prepare a self-contained lookbook and standalone OCR card. Keep imagery original. Render at a stable viewport with smooth, predictable scroll steps and static content between actions.
3. Use production AppKit/SwiftUI views for the screenshots. Use the app's own capture and stitching entry points for output. A reproducible fixture may drive the native views and stage representative data when interaction alone makes a screenshot unreliable.
4. Use the real recording pipeline with system audio and microphone off. Inspect the MP4 for H.264, visible scroll motion, clean start and end frames, and duration. Use PNG for the still assets and silent H.264 MP4 for the demos. Attach each MP4 to GitHub and use its attachment URL on a line of its own in the README to display an inline player.
5. Replace stale green imagery and map-specific alt text in the README. Keep still image paths relative and remove assets once the README no longer uses them. Preserve unrelated documentation.
6. Open the final visuals at README width and at a narrow width. Check controls and labels for clipping, legibility, and correct states. Confirm all links resolve. Review scene continuity, transparency, red recording state, stitched ordering, and visual privacy. Run the repository checks that apply to any tooling changes and report verification limits in the PR.

## Record and stitch the lookbook

Build the signed worktree app, then open `scripts/readme/lookbook.html` in a dedicated browser window with `?record=1` appended to the file URL. Leave the browser window at the top of the page. `scripts/karuto` uses this worktree’s build. Run these commands from a terminal with the same capture authorization as the app. The window lookup requires `jq` and rejects ambiguous titles.

```sh
window_id=$(scripts/karuto list windows | jq -er '
  [.windows[] | select(.title == "Karuto README Lookbook")] |
  if length == 1 then .[0].id else error("Open exactly one Karuto README Lookbook window") end
')
output_dir=$(mktemp -d "${TMPDIR:-/tmp}/karuto-readme-media.XXXXXX")
scripts/karuto record --window "$window_id" --duration 8 --fps 30 --no-cursor \
  --output "$output_dir/recording-demo.mp4"
```

When recording starts, focus the lookbook and press **R** to reset to the lantern and begin the timed scroll. This mode pauses before moving and stops on the final scene. Capture a browser content area instead by replacing `--window "$window_id"` with `--area DISPLAY_ID X Y WIDTH HEIGHT`. Read the current display IDs with `scripts/karuto list displays`. Area values are global AppKit points measured from the primary display’s bottom-left corner.

Check that the source contains one H.264 video stream, shows motion through all three scenes, and has no audio. For the README demo, capture the dialog and live controls with a second recording process, then export that footage to `assets/screenshots/japandi/recording-demo.mp4`.

```sh
ffprobe -v error -show_entries stream=codec_type,codec_name,width,height:format=duration,size \
  -of json "$output_dir/recording-demo.mp4"
```

For an independent stitch check from the CLI, reopen the fixture without the recording query and return to the top. Keep its viewport visible and frontmost. Select a rectangle inside the moving browser content and substitute its display ID and bounds.

```sh
scripts/karuto scroll --area DISPLAY_ID X Y WIDTH HEIGHT --duration 30 \
  --output "$output_dir/scrolling-result.png"
```

If automatic input cannot find the moving pane, narrow the rectangle to the document and retry. For manual capture, add `--manual`, keep `--duration`, and scroll slowly with enough overlap between browser viewports. Verify that the result includes the three scenes in order and that Karuto does not report a partial capture before using the result as the source for the scrolling demo.
