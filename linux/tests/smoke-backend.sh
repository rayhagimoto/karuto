#!/usr/bin/env bash
# Exercise the public CLI with synthetic content on a private Wayland compositor.
set -euo pipefail

if [[ $# != 1 || ! -x $1 ]]; then
  printf 'Usage: %s /path/to/karuto\n' "$0" >&2
  exit 2
fi
binary=$(realpath "$1")
script_dir=$(dirname "$(realpath "$0")")
for tool in sway swaymsg swaybg grim jq magick fc-match ffmpeg ffprobe tesseract python3 rg; do
  command -v "$tool" >/dev/null || { printf 'Missing test dependency: %s\n' "$tool" >&2; exit 2; }
done
python3 -c 'import gi; gi.require_version("Gtk", "4.0")'

staging=$(mktemp -d "${TMPDIR:-/tmp}/karuto-backend.XXXXXX")
runtime="$staging/runtime"
mkdir -m 700 "$runtime"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK HYPRLAND_INSTANCE_SIGNATURE DBUS_SESSION_BUS_ADDRESS
export XDG_RUNTIME_DIR="$runtime" XDG_CONFIG_HOME="$staging/config" XDG_STATE_HOME="$staging/state"
export XDG_DATA_HOME="$staging/data" XDG_CACHE_HOME="$staging/cache"
export GDK_BACKEND=wayland GSK_RENDERER=cairo
compositor=
document=
capture=

cleanup() {
  local exit_status=$? pid
  for pid in "$capture" "$document" "$compositor"; do
    if [[ -n $pid ]]; then
      kill "$pid" 2>/dev/null || :
      wait "$pid" 2>/dev/null || :
    fi
  done
  if (( exit_status != 0 )); then
    printf 'Backend smoke failed. Logs and fixtures: %s\n' "$staging" >&2
  fi
}
trap cleanup EXIT

cat > "$staging/sway.conf" <<'SWAY'
xwayland disable
seat seat0 fallback true
output HEADLESS-1 mode --custom 800x600@144Hz position 0 0 scale 1 bg #252c36 solid_color
output HEADLESS-2 mode 1200x900 position -600 0 scale 1.5 transform 90 bg #2053a2 solid_color
SWAY
WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=2 WLR_RENDERER=pixman sway -c "$staging/sway.conf" > "$staging/sway.log" 2>&1 &
compositor=$!
shopt -s nullglob
for _ in {1..100}; do
  sockets=("$runtime"/sway-ipc.*.sock)
  for socket in "$runtime"/wayland-*; do
    if [[ -S $socket ]]; then export WAYLAND_DISPLAY="${socket##*/}"; break; fi
  done
  if (( ${#sockets[@]} == 1 )) && [[ -n ${WAYLAND_DISPLAY:-} ]]; then break; fi
  kill -0 "$compositor" 2>/dev/null
  sleep 0.05
done
(( ${#sockets[@]} == 1 )) && [[ -n ${WAYLAND_DISPLAY:-} ]]
export SWAYSOCK="${sockets[0]}"

sway_command() {
  swaymsg "$@" | jq -e 'all(.[]; .success == true)' >/dev/null
}

wait_for_background() {
  for _ in {1..100}; do
    grim -o "$1" "$staging/probe.png"
    if [[ $(magick "$staging/probe.png" -format '%[pixel:p{1,1}]' info:) == "$2" ]]; then
      return
    fi
    sleep 0.05
  done
  return 1
}

"$binary" list displays | jq -e '
  .displays[] | select(.id == "HEADLESS-2") |
  .scale == 1.5 and .bounds == {"x":-600,"y":0,"width":600,"height":800}
'
mkdir "$staging/shim"
cat > "$staging/shim/hyprctl" <<'SHIM'
#!/bin/sh
reply() {
case "$1" in
monitors)
  printf '%s\n' '[{"name":"HEADLESS-2","x":-600,"y":0,"width":1200,"height":900,"scale":1.5,"focused":true,"transform":1}]'
  ;;
clients)
  printf '%s\n' '[
    {"stableId":"12ab","address":"0x3210","mapped":true,"hidden":false,"visible":true,"at":[-580,10],"size":[500,750],"class":"fixture.visible","title":"Shared Window Title","pid":90001,"floating":false},
    {"stableId":"12ac","address":"0x3220","mapped":true,"hidden":false,"visible":false,"at":[-580,10],"size":[500,750],"class":"fixture.inactive","title":"Shared Window Title","pid":90002,"floating":false},
    {"address":"0x3212","mapped":true,"hidden":false,"at":[-580,10],"size":[500,750],"class":"fixture.old","title":"Shared Window Title","pid":90003,"floating":false}
  ]'
  ;;
cursorpos)
  printf '%s\n' '{"x":-550,"y":270}'
  ;;
*) exit 1 ;;
esac
}
case "$1" in
--batch)
  [ "$2" = 'j/monitors ; j/clients ; j/cursorpos' ] || exit 1
  if [ "$KARUTO_HYPR_FIXTURE" = batch ]; then
    reply monitors
    reply clients
    reply cursorpos
  else
    reply monitors
    printf '%s\n' 'invalid batch reply'
  fi
  ;;
-j)
  [ "$KARUTO_HYPR_FIXTURE" = fallback ] || exit 1
  reply "$2"
  ;;
*) exit 1 ;;
esac
SHIM
chmod +x "$staging/shim/hyprctl"
with_hyprland_fixture() {
  PATH="$staging/shim:$PATH" HYPRLAND_INSTANCE_SIGNATURE=fixture "$binary" "$@"
}
for route in batch fallback; do
  KARUTO_HYPR_FIXTURE="$route" with_hyprland_fixture list displays | jq -e '
    .displays == [{"id":"HEADLESS-2","name":"HEADLESS-2","scale":1.5,
                   "bounds":{"x":-600,"y":0,"width":600,"height":800}}]
  '
  KARUTO_HYPR_FIXTURE="$route" with_hyprland_fixture list windows | jq -e '
    (.windows | map(.id) | sort) == ["0x3212","12ab"] and
    all(.windows[]; .title == "Shared Window Title")
  '
done
wait_for_background HEADLESS-1 'srgb(37,44,54)'
wait_for_background HEADLESS-2 'srgb(32,83,162)'
"$binary" screenshot --display HEADLESS-2 --output "$staging/display.png" |
  jq -e '.width == 900 and .height == 1200'
"$binary" screenshot --area HEADLESS-2 -581 11 37 31 --output "$staging/area.png" |
  jq -e '.width == 56 and .height == 47'
magick "$staging/probe.png" -crop 56x47+28+16 +repage "$staging/expected.png"
magick compare -metric AE "$staging/expected.png" "$staging/area.png" null:
if "$binary" screenshot --display HEADLESS-1 --output "$staging/area.png" > /dev/null 2>"$staging/collision.json"; then
  printf 'A screenshot replaced an existing output\n' >&2
  exit 1
fi
jq -e '.code == 1 and (.error | contains("already exists"))' "$staging/collision.json"
magick compare -metric AE "$staging/expected.png" "$staging/area.png" null:

font=$(fc-match -f '%{file}' sans)
magick -size 900x1200 xc:white -font "$font" -pointsize 72 -fill black -gravity center \
  -annotate 0 $'Karuto Fixture\nWayland Capture' "$staging/text.png"
sway_command "output HEADLESS-2 bg $staging/text.png stretch"
wait_for_background HEADLESS-2 'srgb(255,255,255)'
"$binary" ocr --display HEADLESS-2 | jq -e '
  .text == "Karuto Fixture\nWayland Capture" and (.words | length) == 4 and
  all(.words[]; .rect.width > 0 and .rect.height > 0)
'

"$binary" record --area HEADLESS-1 100 100 200 120 --duration 1.6 --no-cursor \
  --output "$staging/recording.mp4" > "$staging/recording.json" &
capture=$!
for _ in {1..100}; do
  partials=("$staging"/.karuto-*.partial)
  if (( ${#partials[@]} == 1 )); then break; fi
  kill -0 "$capture"
  sleep 0.05
done
sleep 0.65
sway_command 'output HEADLESS-1 bg #299464 solid_color'
wait "$capture"
capture=
jq -e '.width == 200 and .height == 120 and .duration > 1.2' "$staging/recording.json"
ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of csv=p=0 "$staging/recording.mp4" |
  rg -qx h264
ffmpeg -v error -i "$staging/recording.mp4" -vf scale=1:1 -pix_fmt rgb24 -f rawvideo "$staging/video-colors.rgb"
python3 - "$staging/video-colors.rgb" <<'PY'
from pathlib import Path
import sys

frames = Path(sys.argv[1]).read_bytes()
assert len(frames) >= 20 * 3
assert all(abs(a - b) <= 6 for a, b in zip(frames[:3], (37, 44, 54))), frames[:3]
assert all(abs(a - b) <= 6 for a, b in zip(frames[-3:], (41, 148, 100))), frames[-3:]
PY

texture="$staging/quality-texture.png"
magick -seed 42 -size 800x600 plasma:fractal -depth 8 "PNG24:$texture"
sway_command "output HEADLESS-1 bg \"$texture\" fill"
wait_for_background HEADLESS-1 "$(magick "$texture" -format '%[pixel:p{1,1}]' info:)"
previous_size=0
# Use the same detailed content for each profile and check that compression, size and cadence behave independently.
for quality in smaller-file balanced larger-file native; do
  video="$staging/quality-$quality.mp4"
  "$binary" record --area HEADLESS-1 100 100 320 200 --duration 1 --fps 60 --quality "$quality" --no-cursor --output "$video"
  ffprobe -v error -select_streams v:0 -show_entries stream=width,height,avg_frame_rate -of json "$video" |
    jq -e '.streams[0] | .width == 320 and .height == 200 and .avg_frame_rate == "60/1"'
  bytes=$(stat -c %s "$video")
  printf '%s quality: %s bytes\n' "$quality" "$bytes"
  (( bytes > previous_size ))
  previous_size=$bytes
done

sway_command 'focus output HEADLESS-1'
GTK_A11Y=none python3 "$script_dir/recording-motion.py" > "$staging/motion.log" 2>&1 &
document=$!
for _ in {1..100}; do
  if swaymsg -r -t get_tree | jq -e '
    any(.. | objects; .app_id == "local.karuto.MotionFixture" and .fullscreen_mode == 1)
  ' >/dev/null; then break; fi
  kill -0 "$document"
  sleep 0.05
done
swaymsg -r -t get_outputs | jq -e '
  any(.[]; .name == "HEADLESS-1" and .current_mode.refresh == 144000)
' >/dev/null
for fps in 30 60 120; do
  video="$staging/recording-${fps}.mp4"
  "$binary" record --area HEADLESS-1 10 20 120 100 --duration 3 --fps "$fps" --no-cursor --output "$video"
  ffprobe -v error -select_streams v:0 -show_packets -show_streams -of json "$video" > "$staging/rate-${fps}.json"
  ffmpeg -v error -i "$video" -vf crop=96:40:10:20 -fps_mode passthrough -pix_fmt gray -f rawvideo "$staging/motion-${fps}.gray"
  python3 - "$fps" "$staging/rate-${fps}.json" "$staging/motion-${fps}.gray" <<'PY'
from fractions import Fraction
import json
from pathlib import Path
import sys

fps = int(sys.argv[1])
metadata = json.loads(Path(sys.argv[2]).read_text())
stream = metadata["streams"][0]
assert Fraction(stream["avg_frame_rate"]) == Fraction(stream["r_frame_rate"]) == fps, stream
assert (stream["width"], stream["height"]) == (120, 100), stream
pts = sorted(int(packet["pts"]) for packet in metadata["packets"])
time_base = Fraction(stream["time_base"])
assert all((end - start) * time_base == Fraction(1, fps) for start, end in zip(pts, pts[1:])), pts
assert abs(len(pts) / fps - 3) < 0.2, len(pts)

# Decode the bits painted by the fixture so repeated images do not pass as fresh frames.
raw = Path(sys.argv[3]).read_bytes()
frame_bytes = 96 * 40
assert len(raw) == len(pts) * frame_bytes, (len(raw), len(pts))
ids = {
    tuple(raw[start + 8 * 96 + x] > 128 for x in range(4, 96, 8))
    for start in range(0, len(raw), frame_bytes)
}
print(f"{fps} fps: {len(ids)} distinct source frames across {len(pts)} decoded frames")
assert len(ids) >= len(pts) * 0.95, (fps, len(ids), len(pts))
PY
done
kill "$document"
wait "$document" 2>/dev/null || :
document=

python3 "$script_dir/scroll-fixture.py" > "$staging/document.log" 2>&1 &
document=$!
wait_for_background HEADLESS-1 'srgb(250,13,185)'
if "$binary" scroll --area HEADLESS-1 0 0 590 600 --manual --duration 1 \
    --output "$staging/stationary.png" > /dev/null 2>"$staging/stationary.json"; then
  printf 'Scrolling accepted a stationary viewport\n' >&2
  exit 1
fi
[[ ! -e "$staging/stationary.png" ]]
"$binary" scroll --area HEADLESS-1 0 0 590 600 --manual --duration 5 \
  --output "$staging/scroll.png" > "$staging/scroll.json" &
capture=$!
sleep 0.5
for _ in {1..11}; do
  kill -USR1 "$document"
  sleep 0.3
done
wait "$capture"
capture=
jq -e '.width >= 540 and .height >= 1250 and .partial == false' "$staging/scroll.json"
printf '\nPassed backend capture, OCR, recording, and scrolling checks. Fixtures: %s\n' "$staging"
