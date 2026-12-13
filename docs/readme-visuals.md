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
| Copy text directly from the screen | `assets/screenshots/japandi/inline-ocr.png` | Use a warm-paper materials card containing “White oak”, “Rice paper”, and “Natural linen”. Select one phrase with the actual OCR overlay and keep the text and selection legible. |
| Capture a scrolling page | `assets/screenshots/japandi/scrolling-capture.png` and `scrolling-result.png` | Start on the lantern, scroll into the vase or linen, and capture Karuto's verified bounds and session controls after it adds content. Export the actual stitched PNG and check that all three scenes appear once in order. |
| Record the screen | `assets/screenshots/japandi/recording-setup.png` | Open Screen Recording setup. Show the Default 8 Mbps preset, 30 fps, and audio off. Keep the setup title, controls, and Start Recording action legible. |
| Record the screen | `assets/screenshots/japandi/recording-capture.png` and `recording-demo.mp4` | Show a live recording state with Karuto's red frame and stop control. In a five- to eight-second silent Area or Window capture, pause on the lantern, scroll through the vase, and settle on the linen. Use a static linked poster in the README and link directly to the H.264 MP4 for playback. |
| Use the capture preview | `assets/screenshots/japandi/result-preview.png` | Capture the annotated lantern scene with Karuto. Show the corner preview, its metadata, and its action buttons, with a close crop and warm background. |
| Customize Karuto | `assets/screenshots/japandi/settings-appearance-current.png` and `settings-shortcuts-current.png` | Show explicit Light appearance in the first window and representative shortcuts plus the macOS shortcut guidance in the second. Align their crop, margins, and scale. Keep tap targets and labels readable. |
| Installation and getting started | Existing feature visuals as references | Keep these steps text-first and link to the relevant feature sections where useful. Credits, License, Alpha limitations, CLI, and Development remain text-first. |

## Capture and integration

1. Build the worktree's complete app and verify the signing requirement and icon. Use the signed dev build and existing macOS capture authorization. Keep sample content local. Work with a single controlled desktop surface and capture only the staged window or its documented region.
2. Prepare a self-contained lookbook and standalone OCR card. Keep imagery original. Render at a stable viewport with smooth, predictable scroll steps and static content between actions.
3. Use production AppKit/SwiftUI views for the screenshots. Use the app's own capture and stitching entry points for output. A reproducible fixture may drive the native views and stage representative data when interaction alone makes a screenshot unreliable.
4. Use the real recording pipeline with system audio and microphone off. Inspect the MP4 for H.264, visible scroll motion, clean start and end frames, and duration. Use PNG for the still assets and keep the media compact.
5. Replace stale green imagery and map-specific alt text in the README. Keep local asset links relative. Link the stitched result and video, and omit stale asset files once they have no repository references. Preserve unrelated documentation.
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

Inspect the result before copying it into `assets/screenshots/japandi`. The output should contain one H.264 video stream, show motion through all three scenes, and contain no audio.

```sh
ffprobe -v error -show_entries stream=codec_type,codec_name,width,height:format=duration,size \
  -of json "$output_dir/recording-demo.mp4"
```

For the stitched PNG, reopen the fixture without the recording query and return to the top. Keep its viewport visible and frontmost. Select a rectangle inside the browser content, and substitute its display ID and bounds in the following command.

```sh
scripts/karuto scroll --area DISPLAY_ID X Y WIDTH HEIGHT --duration 30 \
  --output "$output_dir/scrolling-result.png"
```

If automatic input cannot find the moving pane, narrow the rectangle to the document and retry. For manual capture, add `--manual`, keep `--duration`, and scroll slowly with enough overlap between browser viewports. Verify that the result includes the three scenes in order and that Karuto does not report a partial capture before copying it into `assets/screenshots/japandi`.
