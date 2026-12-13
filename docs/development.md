# Development and testing

Karuto targets macOS 15 or later. To build it, install Xcode or Command Line Tools with the macOS 27 SDK, Rust and Cargo, and `librsvg` (`rsvg-convert`). From the repository root, build and launch with:

```sh
bash scripts/build.sh
open dist/Karuto.app
```

The build selects an Apple Development certificate when exactly one is available. Set `KARUTO_SIGN_IDENTITY` to a certificate fingerprint when needed. `KARUTO_SIGN_IDENTITY=-` creates an ad-hoc build, whose privacy grants may need renewing after a rebuild.

For scripting, build the development app and skip first-launch setup for that run:

```sh
KARUTO_DEV_BUILD=1 bash scripts/build.sh
"dist/Karuto Dev.app/Contents/MacOS/Karuto" --dev-skip-setup
```

The development app keeps its own preferences and uses the normal signing identity. The setup flag leaves onboarding progress intact. Screen capture and automatic scrolling still require their macOS permissions.

Run the Swift and Rust test suites with:

```sh
bash scripts/test.sh
```

The script tests the Rust stitcher, builds its release library, and runs Swift tests. Automated tests cover geometry, UI behavior, settings, storage, CLI parsing, and stitching. Run the app for changes affecting actual screen capture, permissions, display placement, input, or playback.

## Manual checks

For the affected workflow, check selection and capture on each available display, permission denial and recovery, and the resulting file or clipboard content. For recording changes, play back the output and check the selected audio sources. For scrolling changes, exercise automatic and manual scrolling in a browser or native app and inspect the stitched result. Check visible UI changes in the running app.

## Releases

Update the app version and build number in `Resources/Info.plist` and summarize user-visible changes in the root changelog. Review the release PR against `main`, run the test suite, and smoke-test a complete app build. After merging, tag the verified commit on `main` and use the changelog to write the GitHub release notes. Mark Alpha releases as pre-releases. Publish the tagged source with instructions to clone the tag and build Karuto locally.

## Memory measurements

The idle target is less than 50 MiB. Use a signed release build, close the overlay, previews, and Settings, finish recordings, and let work settle. Find the process with `pgrep -x Karuto`, then substitute its PID below:

```sh
bash scripts/memory.sh PID footprint 50
bash scripts/memory.sh PID rss 50
```

Record physical footprint and RSS separately along with the workload, display resolution, and open preview count. Measure fresh background launch and post-capture idle separately. The script cannot establish whether the app is idle, and active capture peaks are distinct from the idle target.
