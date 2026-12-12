#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

if [[ $# -ne 1 ]]; then
  echo "Usage: bash scripts/readme/capture-stills.sh OUTPUT_DIRECTORY" >&2
  exit 2
fi
mkdir -p "$1"
output_dir=$(cd "$1" && pwd)
capture_dir=$(mktemp -d "${TMPDIR:-/tmp}/karuto-readme-stills.XXXXXX")
trap 'rm -rf "$capture_dir"' EXIT

chrome=${KARUTO_README_CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}
if [[ ! -x "$chrome" ]]; then
  echo "Set KARUTO_README_CHROME to a Chrome executable." >&2
  exit 1
fi

render_fixture() {
  "$chrome" --headless --no-first-run --disable-background-networking --hide-scrollbars \
    --window-size="960,${3:-650}" --user-data-dir="$capture_dir/browser" \
    --screenshot="$capture_dir/$1.png" "file://$PWD/scripts/readme/$2" >/dev/null
}

render_fixture lookbook lookbook.html
render_fixture lookbook-scrolled lookbook.html 1800
render_fixture ocr-card ocr-card.html

cargo build --manifest-path stitcher/Cargo.toml --release --offline
export KARUTO_README_SHOTS="$capture_dir"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"

capture_views() {
  swift test --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" \
    --security-path "$PWD/.build/security" -debug-info-format none --filter "$1"
}

capture_views ReadmeScreenshotCapture/exportNativeViews
capture_views ReadmeScreenshotCapture/exportLiveText
files=(
  annotation-palette-size.png area-annotations.png capture-toolbar-light.png inline-ocr.png
  recording-capture.png recording-setup.png result-preview.png scrolling-capture.png
  settings-appearance-current.png settings-shortcuts-current.png toolbar-size-slider.png
)
for file in "${files[@]}"; do
  if [[ ! -s "$capture_dir/shots/$file" ]]; then
    echo "Capture did not produce $file." >&2
    exit 1
  fi
done
for file in "${files[@]}"; do
  cp "$capture_dir/shots/$file" "$output_dir/$file"
done
