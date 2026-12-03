#!/bin/bash
# Kite smoothness comparison, run by .github/workflows/emulator-test.yml after the smoke test.
# Usage: tools/perf.sh <outdir> <older.apk> <newer.apk>
# Installs each build fresh, twice, alternating (old, new, old, new) so both get the same emulator,
# and measures:
#   - cold start: `am start -W` TotalTime, median of 3 launches
#   - idle redraw: frames drawn in 5 s on the Home feed with nothing touched (decorative motion)
#   - scroll: jank stats from `dumpsys gfxinfo` while flinging the Home feed down and back up
# The emulator draws with a software GPU (swiftshader), so absolute numbers are far slower than a
# phone. Only the comparison between the two builds means anything.
# Never fails the job: it only reports.
OUT=${1:-out}; OLD=$2; NEW=$3
PKG=app.kite
mkdir -p "$OUT/perf"
LOG="$OUT/perf/perf.txt"; : > "$LOG"
say() { echo "$*" | tee -a "$LOG"; }

if [ -z "$OLD" ] || [ ! -f "$OLD" ] || [ ! -f "$NEW" ] || [ "$OLD" = "$NEW" ]; then
  say "perf: need two different APKs (got '$OLD' and '$NEW'); skipped"
  exit 0
fi

# Real-device conditions: animations on, so Kite's synthwave motion runs as it does on the phone.
for k in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $k 1; done
SIZE=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1); W=${SIZE%x*}; H=${SIZE#*x}
X=$((W / 2)); Y1=$((H * 3 / 4)); Y2=$((H * 3 / 10))

median() { sort -n | awk '{a[NR]=$1} END {print (NR ? a[int((NR+1)/2)] : "")}'; }
field() { grep -m1 "$1" "$2" | sed 's/^[^:]*: *//' | grep -o '^[0-9.]*'; } # the number after the colon

measure() { # $1 label  $2 apk  $3 round
  local tag="$1-r$3" f
  if ! timeout 60 adb wait-for-device 2>/dev/null; then say "$tag: the emulator went away; skipped"; return; fi
  adb uninstall $PKG >/dev/null 2>&1
  adb install -r -g "$2" >/dev/null 2>&1 || { say "$tag: install failed"; return; }
  # first launch: lets the app set itself up and fetch the feed once
  adb shell am start -W -n $PKG/.MainActivity >/dev/null 2>&1; sleep 15
  local starts=""
  for i in 1 2 3; do
    t=$(adb shell am start -W -S -n $PKG/.MainActivity 2>/dev/null | grep -m1 TotalTime | grep -o '[0-9]*')
    starts="$starts $t"; sleep 6
  done
  local start; start=$(echo $starts | tr ' ' '\n' | median)
  sleep 12 # feed on screen
  adb shell dumpsys gfxinfo $PKG reset >/dev/null; sleep 5
  f="$OUT/perf/$tag-idle.txt"; adb shell dumpsys gfxinfo $PKG > "$f"
  local idle; idle=$(field "Total frames rendered" "$f")
  adb exec-out screencap -p > "$OUT/perf/$tag-home.png" 2>/dev/null
  adb shell dumpsys gfxinfo $PKG reset >/dev/null
  for i in 1 2 3 4 5 6 7 8; do adb shell input swipe $X $Y1 $X $Y2 120; sleep 1; done
  for i in 1 2 3 4; do adb shell input swipe $X $Y2 $X $Y1 120; sleep 1; done
  sleep 1
  f="$OUT/perf/$tag-scroll.txt"; adb shell dumpsys gfxinfo $PKG > "$f"
  local frames jank p50 p90 p95 p99 bmp ui
  frames=$(field "Total frames rendered" "$f"); jank=$(grep -m1 "Janky frames:" "$f" | sed 's/.*Janky frames: *//')
  p50=$(field "50th percentile" "$f"); p90=$(field "90th percentile" "$f")
  p95=$(field "95th percentile" "$f"); p99=$(field "99th percentile" "$f")
  bmp=$(field "Number Slow bitmap uploads" "$f"); ui=$(field "Number Slow UI thread" "$f")
  if ! adb shell pidof $PKG >/dev/null 2>&1; then say "$tag: Kite was not running at the end of the run"; fi
  say "| $1 (round $3) | ${start}ms | $idle | $frames | $jank | ${p50}/${p90}/${p95}/${p99} ms | $ui | $bmp |"
}

OLDN=$(basename "$OLD" .apk | sed 's/^Kite-//'); NEWN=$(basename "$NEW" .apk | sed 's/^Kite-//')
say "## Smoothness: $OLDN vs $NEWN (emulator, software GPU: compare the rows, not the absolute numbers)"
say ""
say "| Build | Cold start (median of 3) | Frames drawn in 5 s idle on Home | Frames while scrolling | Janky frames | Frame time p50/p90/p95/p99 | Slow UI thread | Slow bitmap uploads |"
say "|---|---|---|---|---|---|---|---|"
for r in 1 2; do
  measure "$OLDN" "$OLD" $r
  measure "$NEWN" "$NEW" $r
done
say ""
say "Idle frames are redraws with nothing on screen moving except Kite's decorations; fewer is better for smoothness and battery."

for k in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $k 0; done
grep '^| [0-9]' "$LOG" | while read -r l; do echo "::notice title=Kite perf::$l"; done
cat "$LOG" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit 0
