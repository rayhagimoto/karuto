#!/usr/bin/env bash
# Compare exported screenshots with known compositor pixels in a private Sway session.
set -euo pipefail

if [[ $# != 1 || ! -x $1 ]]; then
  printf 'Usage: %s /path/to/karuto\n' "$0" >&2
  exit 2
fi
binary=$(realpath "$1")
test_dir=$(dirname "$(realpath "$0")")
test_tools=(sway swaymsg swaybg swaybar grim wtype wl-paste jq magick timeout cc pkg-config)
if [[ ${KARUTO_TEST_RECORDING:-0} == 1 ]]; then
  test_tools+=(ffmpeg ffprobe)
fi
for tool in "${test_tools[@]}"; do
  command -v "$tool" >/dev/null || { printf 'Missing test dependency: %s\n' "$tool" >&2; exit 2; }
done

staging=$(mktemp -d "${TMPDIR:-/tmp}/karuto-wayland.XXXXXX")
runtime="$staging/runtime"
mkdir -m 700 "$runtime"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK HYPRLAND_INSTANCE_SIGNATURE DBUS_SESSION_BUS_ADDRESS
export XDG_RUNTIME_DIR="$runtime"
export XDG_CONFIG_HOME="$staging/config" XDG_STATE_HOME="$staging/state"
export XDG_DATA_HOME="$staging/data" XDG_CACHE_HOME="$staging/cache"
mkdir -p "$XDG_CONFIG_HOME/karuto" "$XDG_STATE_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME"
prefs="$XDG_CONFIG_HOME/karuto/preferences.json"
output=HEADLESS-2
origin_x=-960
scale=1
child=
compositor=
pointer=
keyboard=
sway_log="$staging/sway.log"
log=

cleanup() {
  if [[ -n $child ]]; then
    kill "$child" 2>/dev/null || :
    wait "$child" 2>/dev/null || :
  fi
  for device in "$pointer" "$keyboard"; do
    if [[ -n $device ]]; then
      kill "$device" 2>/dev/null || :
      wait "$device" 2>/dev/null || :
    fi
  done
  if [[ -n $compositor ]]; then
    kill "$compositor" 2>/dev/null || :
    wait "$compositor" 2>/dev/null || :
  fi
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s (fixtures in %s)\n' "$1" "$staging" >&2
  [[ ! -f $sway_log ]] || cat "$sway_log" >&2
  [[ ! -f $log ]] || cat "$log" >&2
  exit 1
}

cat > "$staging/sway.conf" <<'SWAY'
xwayland disable
seat seat0 fallback true
output HEADLESS-1 mode 960x600 position 0 0 scale 1.5 bg #2f87c5 solid_color
output HEADLESS-2 mode 960x600 position -960 0 bg #b95631 solid_color
bar test-fixture {
    mode dock
    position top
    height 30
    workspace_buttons no
    binding_mode_indicator no
    tray_output none
    colors {
        background #43bd57
    }
}
SWAY
WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=2 WLR_RENDERER=${WLR_RENDERER:-pixman} sway -c "$staging/sway.conf" > "$sway_log" 2>&1 &
compositor=$!
shopt -s nullglob
for _ in {1..100}; do
  sockets=("$runtime"/sway-ipc.*.sock)
  for socket in "$runtime"/wayland-*; do
    if [[ -S $socket ]]; then export WAYLAND_DISPLAY="${socket##*/}"; break; fi
  done
  if (( ${#sockets[@]} == 1 )) && [[ -n ${WAYLAND_DISPLAY:-} ]]; then break; fi
  kill -0 "$compositor" 2>/dev/null || fail 'private Sway shut down'
  sleep 0.05
done
(( ${#sockets[@]} == 1 )) && [[ -n ${WAYLAND_DISPLAY:-} ]] || fail 'private Sway did not start'
export SWAYSOCK="${sockets[0]}"

# With the headless backend alone, the seat advertises neither input capability.
read -r -a wayland_flags <<< "$(pkg-config --cflags --libs wayland-client)"
cc -Wall -Wextra -Werror "$test_dir/wayland-pointer.c" -o "$staging/wayland-pointer" "${wayland_flags[@]}"
mkfifo "$staging/pointer-input"
"$staging/wayland-pointer" < "$staging/pointer-input" > "$staging/pointer.log" 2>&1 &
pointer=$!
exec {pointer_input}> "$staging/pointer-input"
wtype -s 600000 > "$staging/keyboard.log" 2>&1 &
keyboard=$!
for _ in {1..100}; do
  if swaymsg -r -t get_seats | jq -e 'any(.[]; .name == "seat0" and .capabilities == 3)' >/dev/null; then break; fi
  kill -0 "$pointer" "$keyboard" 2>/dev/null || fail 'private Wayland input devices shut down'
  sleep 0.05
done
swaymsg -r -t get_seats | jq -e 'any(.[]; .name == "seat0" and .capabilities == 3)' >/dev/null \
  || fail 'private seat has no pointer or keyboard'

sway_command() {
  swaymsg "$@" | jq -e 'all(.[]; .success == true)' >/dev/null
}

pixel() {
  magick "$1" -format "%[pixel:p{$2,$3}]" info:
}

screen() {
  grim -o "$output" -s "$scale" "$1"
}

wait_for_pixel() {
  local file=$1 x=$2 y=$3 expected=$4
  for _ in {1..100}; do
    screen "$file"
    [[ "$(pixel "$file" "$x" "$y")" == "$expected" ]] && return
    sleep 0.05
  done
  fail "wanted $expected at $x,$y and saw $(pixel "$file" "$x" "$y")"
}

move_pointer() {
  # Virtual-pointer motion uses the whole layout, whose logical x range is -960..640.
  printf 'move %d %d 1600 600\n' "$((origin_x + 960 + $1))" "$2" >&"$pointer_input"
}

button_pointer() {
  printf '%s\n' "$1" >&"$pointer_input"
}

select_area() {
  move_pointer 60 8
  button_pointer down
  move_pointer 220 128
  button_pointer up
}

launch() {
  local case_name=$1 frozen=$2 auto_save=$3 delay=${4:-0} action=${5:-area} output_folder="$staging/$1"
  log="$staging/$case_name.log"
  mkdir -p "$output_folder"
  jq -n --argjson frozen "$frozen" --argjson save "$auto_save" --argjson delay "$delay" --arg dir "$output_folder" \
    '{freeze_display:$frozen, snapshot:{delay_seconds:$delay}, save_folder:$dir, auto_save:$save, auto_copy:false, preview:false}' > "$prefs"
  sway_command "focus output $output"
  move_pointer 110 180
  "$binary" capture "$action" > "$log" 2>&1 &
  child=$!
}

wait_for_shade() {
  local case_name=$1 file="$staging/overlay-$1.png" shaded=
  for _ in {1..100}; do
    screen "$file"
    shaded=$(pixel "$file" 50 10)
    if [[ $shaded != 'srgb(67,189,87)' ]]; then break; fi
    kill -0 "$child" 2>/dev/null || fail 'Karuto closed before showing selection'
    sleep 0.05
  done
  [[ $shaded =~ ^srgb\(([0-9]+),([0-9]+),([0-9]+)\)$ ]] || fail "unrecognized overlay pixel $shaded"
  (( BASH_REMATCH[1] < 67 && BASH_REMATCH[2] < 189 && BASH_REMATCH[3] < 87 )) \
    || fail "selection did not shade the top-layer bar in $case_name capture"
  printf 'Top-layer bar with %s selection open: %s\n' "$case_name" "$shaded"
}

wait_for_exit() {
  for _ in {1..100}; do
    if ! kill -0 "$child" 2>/dev/null; then
      wait "$child" || fail 'Karuto exited with an error'
      child=
      return
    fi
    sleep 0.05
  done
  fail 'Karuto did not exit after finishing the capture'
}

verify_pixels() {
  local case_name=$1 fixture=$2 actual=$3 crop=$4 expected="$staging/expected-$1.png"
  [[ "$(magick identify -format '%wx%h' "$actual")" == "${crop%%+*}" ]] || fail "$case_name crop dimensions"
  magick "$fixture" -crop "$crop" +repage "$expected"
  magick compare -metric AE "$expected" "$actual" null: 2>"$staging/diff-$case_name.txt" \
    || fail "$case_name capture differs from the expected frame by $(cat "$staging/diff-$case_name.txt") pixels"
}

verify_export() {
  local files=("$staging/$1"/*.png)
  (( ${#files[@]} == 1 )) || fail "$1 capture did not save one PNG"
  verify_pixels "$1" "$2" "${files[0]}" "$3"
}

verify_video_pixel() {
  local video=$1 x=$2 y=$3 before=$4 after=$5
  ffmpeg -hide_banner -v error -i "$video" -vf "format=rgb24,crop=1:1:$x:$y" \
    -fps_mode passthrough -f rawvideo pipe:1 | od -An -t u1 -w3 -v | awk -v before="$before" -v after="$after" '
      function near(channel, target) { return channel >= target - 14 && channel <= target + 14 }
      function matches(rgb) { return near($1, rgb[1]) && near($2, rgb[2]) && near($3, rgb[3]) }
      BEGIN { split(before, first); split(after, last) }
      NR == 1 && !matches(first) { invalid = 1 }
      !matches(first) && !matches(last) { invalid = 1 }
      { reached_end = matches(last) }
      END { exit (NR < 8 || invalid || !reached_end) }
    '
}

for case_name in live frozen; do
  frozen=false
  if [[ $case_name == frozen ]]; then frozen=true; fi
  sway_command "output $output bg #b95631 solid_color"
  before="$staging/before-$case_name.png"
  after="$staging/after-$case_name.png"
  wait_for_pixel "$before" 80 80 'srgb(185,86,49)'
  wait_for_pixel "$before" 50 10 'srgb(67,189,87)'
  launch "$case_name" "$frozen" true
  wait_for_shade "$case_name"
  sway_command "output $output bg #1f7abf solid_color"
  select_area
  expected_inside='srgb(31,122,191)'
  if [[ $frozen == true ]]; then expected_inside='srgb(185,86,49)'; fi
  wait_for_pixel "$staging/aperture-$case_name.png" 80 80 "$expected_inside"
  wtype -k Return
  wait_for_exit
  wait_for_pixel "$after" 80 80 'srgb(31,122,191)'
  if [[ $frozen == true ]]; then
    verify_export "$case_name" "$before" 160x120+60+8
  else
    verify_export "$case_name" "$after" 160x120+60+8
  fi
done

sway_command "output $output bg #b95631 solid_color"
before="$staging/before-toggle.png"
after="$staging/after-toggle.png"
wait_for_pixel "$before" 80 80 'srgb(185,86,49)'
launch toggle false true
wait_for_shade toggle
# Focus the toolbar options, then choose Freeze Display.
wtype -k Down -s 50 -k Right -s 50 -k space -s 50 -k Down -s 50 -k Down -s 50 -k Return
wait_for_pixel "$staging/freeze-unmap.png" 50 10 'srgb(67,189,87)'
wait_for_shade toggle
jq -e '.freeze_display == true' "$prefs" >/dev/null || fail 'Freeze Display did not enable'
sway_command "output $output bg #1f7abf solid_color"
select_area
wait_for_pixel "$staging/aperture-toggle.png" 80 80 'srgb(185,86,49)'
wtype -k Return
wait_for_exit
wait_for_pixel "$after" 80 80 'srgb(31,122,191)'
verify_export toggle "$before" 160x120+60+8

sway_command "output $output bg #b95631 solid_color"
wait_for_pixel "$staging/before-delayed.png" 80 80 'srgb(185,86,49)'
launch delayed true true 3
wait_for_shade delayed
select_area
wait_for_pixel "$staging/aperture-delayed.png" 80 80 'srgb(185,86,49)'
wtype -k Return
wait_for_pixel "$staging/countdown.png" 50 10 'srgb(67,189,87)'
sway_command "output $output bg #1f7abf solid_color"
wait_for_exit
after="$staging/after-delayed.png"
wait_for_pixel "$after" 80 80 'srgb(31,122,191)'
verify_export delayed "$after" 160x120+60+8

output=HEADLESS-1
origin_x=0
scale=1.5
fixture="$staging/before-scaled.png"
wait_for_pixel "$fixture" 110 120 'srgb(47,135,197)'
wait_for_pixel "$fixture" 50 10 'srgb(67,189,87)'

output=HEADLESS-2
origin_x=-960
scale=1
launch copy false true
wait_for_shade copy
# Drag on the other monitor before sending the copy shortcut.
output=HEADLESS-1
origin_x=0
scale=1.5
select_area
wait_for_pixel "$staging/aperture-copy.png" 110 120 'srgb(47,135,197)'
wtype -M ctrl -k c -m ctrl
wait_for_exit
timeout 5 wl-paste --no-newline --type image/png > "$staging/clipboard.png" || fail 'Ctrl+C did not copy a PNG'
verify_pixels copy "$fixture" "$staging/clipboard.png" 240x180+90+12
exports=("$staging/copy"/*.png)
(( ${#exports[@]} == 0 )) || fail 'Ctrl+C also saved a PNG'

launch save false false
wait_for_shade save
select_area
wait_for_pixel "$staging/aperture-save.png" 110 120 'srgb(47,135,197)'
wtype -M ctrl -k s -m ctrl
wait_for_exit
verify_export save "$fixture" 240x180+90+12

launch cancel false true
wait_for_shade cancel
shade=$(pixel "$staging/overlay-cancel.png" 110 120)
select_area
wait_for_pixel "$staging/aperture-cancel.png" 110 120 'srgb(47,135,197)'
wtype -k Escape
wait_for_pixel "$staging/cleared-selection.png" 110 120 "$shade"
wtype -k Escape
wait_for_exit
wait_for_pixel "$staging/after-cancel.png" 50 10 'srgb(67,189,87)'
exports=("$staging/cancel"/*.png)
(( ${#exports[@]} == 0 )) || fail 'Escape saved a PNG'

# Text editing needs the original logical scale for the palette coordinates below.
output=HEADLESS-2
origin_x=-960
scale=1
sway_command "output $output bg #b95631 solid_color"
wait_for_pixel "$staging/before-text.png" 370 290 'srgb(185,86,49)'
launch text false true
wait_for_shade text
move_pointer 200 160
button_pointer down
move_pointer 700 470
button_pointer up
wait_for_pixel "$staging/text-area.png" 370 290 'srgb(185,86,49)'

click_pointer() {
  move_pointer "$1" "$2"
  button_pointer down
  button_pointer up
}

# The ninth palette control (Text) sits just above the selected area.
click_pointer 434 130
click_pointer 260 240
wait_for_pixel "$staging/text-edit.png" 360 240 'srgb(122,162,247)'
wtype 'First caption'
click_pointer 300 375
wait_for_pixel "$staging/text-selected.png" 360 240 'srgb(255,255,255)'
# A different point keeps the two independent clicks outside the double-click slop.
click_pointer 315 395
wait_for_pixel "$staging/text-deselected.png" 360 240 'srgb(185,86,49)'
[[ "$(pixel "$staging/text-deselected.png" 415 395)" == 'srgb(185,86,49)' ]] \
  || fail 'a single outside click opened a new text box'

click_pointer 280 250
wait_for_pixel "$staging/text-reselected.png" 360 240 'srgb(255,255,255)'
move_pointer 425 378
printf 'down\nup\ndown\nup\n' >&"$pointer_input"
wait_for_pixel "$staging/text-second-edit.png" 525 378 'srgb(122,162,247)'
wtype 'Second caption'
wtype -k Escape
wait_for_pixel "$staging/text-second-selected.png" 525 378 'srgb(255,255,255)'
wtype -k Escape
wait_for_pixel "$staging/text-second-deselected.png" 525 378 'srgb(185,86,49)'
click_pointer 260 425
wait_for_pixel "$staging/text-third-edit.png" 360 425 'srgb(122,162,247)'
wtype -k Escape -s 100 -k Escape -s 100 -k Escape
wait_for_exit
printf 'Passed text editing, movement, double-click creation, and Escape checks.\n'

if [[ ${KARUTO_TEST_RECORDING:-0} == 1 ]]; then
  output=HEADLESS-2
  origin_x=-960
  scale=1
  sway_command "output $output bg #b95631 solid_color"
  wait_for_pixel "$staging/before-recording.png" 80 80 'srgb(185,86,49)'
  launch recording false false 0 record
  wait_for_shade recording
  select_area
  wait_for_pixel "$staging/aperture-recording.png" 80 80 'srgb(185,86,49)'
  wtype -k Return -s 300 -k Return
  for _ in {1..100}; do
    [[ -S $runtime/karuto/capture-control.sock ]] && break
    kill -0 "$child" 2>/dev/null || fail 'Karuto closed before the recording started'
    sleep 0.05
  done
  [[ -S $runtime/karuto/capture-control.sock ]] || fail 'recording stop socket did not open'
  # Let the recorder drive compositor capture. No diagnostic screenshot should refresh the scene.
  sleep 0.7
  sway_command "output $output bg #1f7abf solid_color"
  sleep 0.7
  "$binary" stop
  wait_for_exit
  recordings=("$staging/recording"/*.mp4)
  (( ${#recordings[@]} == 1 )) || fail 'recording did not save one MP4'
  ffprobe -v error -select_streams v:0 -show_streams -of json "${recordings[0]}" > "$staging/recording-metadata.json"
  jq -e '.streams[0] | .codec_name == "h264" and .width == 160 and .height == 120' \
    "$staging/recording-metadata.json" >/dev/null || fail 'recording codec or dimensions'
  verify_video_pixel "${recordings[0]}" 20 80 '185 86 49' '31 122 191' || fail 'recording did not capture the clean changing desktop'
  verify_video_pixel "${recordings[0]}" 20 5 '67 189 87' '67 189 87' || fail 'recording did not capture the clean panel'
  printf 'Passed recording pixels and stop command checks.\n'
fi

printf 'Passed live, frozen, timer, mixed-scale, clipboard, save, and cancellation checks. Fixtures and PNGs: %s\n' "$staging"
