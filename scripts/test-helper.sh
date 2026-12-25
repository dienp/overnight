#!/bin/sh
# Exercises Sources/helper without root: pmset is a stub that logs its calls,
# the battery, lid and setting are read from files, and the 30 s timer runs
# every 0.2 s. Every scenario has its own directory, so they run side by side.
#
#   sh scripts/test-helper.sh

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
T=$(cd "$T" && pwd -P)
# Only ever signals processes whose pids were recorded by this run.
cleanup() {
  cat "$T"/*/pids 2>/dev/null | while read -r p; do kill -9 "$p" 2>/dev/null; done
  rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

build() {
  out=$1; shift
  xcrun --sdk macosx clang -Wall -Wextra -Werror -Os -mmacosx-version-min=12.0 "$@" \
    "$ROOT/Sources/helper/main.c" -framework IOKit -framework CoreFoundation -o "$T/$out" || exit 1
}
FAST="-DTICK_MS=200 -DSETTLE_MS=800 -DAGREE_MS=100 -DRETRY_MS=20"
build release-build
# shellcheck disable=SC2086
build helper -DHELPER_TEST "-DCOPIES=\"$T/copy.\"" $FAST -g -fsanitize=address,undefined -fno-sanitize-recover=all
build idle -DHELPER_TEST -DREAL_READINGS
# macOS checks a new binary the first time it runs, which can take a second.
for b in release-build helper idle pmset; do "$T/$b" 2>/dev/null; done

cat >"$T/pmset" <<'STUB'
#!/bin/sh
d=${0%/*}
echo "$*" >>"$d/calls"
[ -z "${HOME+x}${USER+x}${HELPER_TEST_DIR+x}" ] || echo "inherited environment" >>"$d/calls"
n=$(cat "$d/fail" 2>/dev/null)
if [ "${n:-0}" -gt 0 ]; then echo $((n - 1)) >"$d/fail"; exit 1; fi
[ "${2:-}" = disablesleep ] && echo "$3" >"$d/state"
exit 0
STUB
chmod +x "$T/pmset"

put() { echo "$2" >"$D/$1.new" && mv "$D/$1.new" "$D/$1"; } # never seen half written
result() { if [ "$1" = 0 ]; then echo "ok    $2"; else echo "FAIL  $2${3:+: $3}"; fi; }
check() { eval "$1"; result $? "$2"; }

# Waits up to 5 s for the expected pmset calls since the last check, then a
# little longer for calls that shouldn't be there.
SEEN=0
calls() { tail -n +$((SEEN + 1)) "$D/calls" | sed 's/-a disablesleep //' | tr '\n' ' '; }
expect() {
  i=0
  while [ "$(calls)" != "$1" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  sleep "${3:-0.5}"
  actual=$(calls)
  SEEN=$(wc -l <"$D/calls")
  [ "$actual" = "$1" ]
  result $? "$2" "expected [$1], got [$actual]"
}

# setup <setting> <battery> <lid closed>
setup() {
  mkdir -m 755 "$D/ctl"
  ln "$T/pmset" "$D/pmset"
  : >"$D/calls"
  put state "$1"; put batt "$2"; put lid "$3"
  sleep 600 & APP=$! # stands in for the app
  echo "$APP" >>"$D/pids"
}
start() {
  HELPER_TEST_DIR="$D" "$T/${1:-helper}" "$D/ctl" "$APP" 2>"$D/stderr" &
  HELPER=$!
  echo "$HELPER" >>"$D/pids"
}
running() { kill -0 "$HELPER" 2>/dev/null; }
# finished <exit code>: waits at most 5 s for it
finished() {
  i=0
  while running && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  running && { result 1 "exits" "still running"; return; }
  wait "$HELPER"; code=$?
  [ "$code" = "$1" ]; result $? "exits with $1" "got $code"
}
quit_app() { kill "$APP"; wait "$APP" 2>/dev/null; }

s01_a_night() {
  setup 0 "battery 80" 0; touch "$D/ctl/hold"; start
  expect "1 " "hold file present: sleep disabled"
  check '[ "$(ls "$D/ctl")" = hold ]' "writes nothing of its own"
  put lid 1; rm "$D/ctl/hold"
  expect "0 sleepnow " "hold dropped with the lid shut: sleep now"
  touch "$D/ctl/hold"
  expect "1 " "hold again"
  check '[ ! -e "$D/ctl/reapplied" ]' "nothing reported as reapplied so far"
  put state 0
  expect "1 " "sleep turned back on outside: hold put back"
  check '[ -f "$D/ctl/reapplied" ] && [ ! -s "$D/ctl/reapplied" ]' "and reported"
  rm "$D/ctl/reapplied"
  put batt "battery 9"
  expect "" "battery at 9%: still holding"
  put batt "battery 8"
  expect "0 sleepnow " "battery at 8%: failsafe lets it sleep"
  check '[ -f "$D/ctl/failsafe" ] && [ ! -s "$D/ctl/failsafe" ]' "and says so"
  put batt "ac 8"
  expect "1 " "plugged in: hold resumes"
  check '[ ! -e "$D/ctl/failsafe" ]' "and the failsafe marker is gone"
  quit_app; finished 0
  expect "0 sleepnow " "app gone: normal sleep back on, sleeps with the lid shut" 0
}
s02_release_lid_open() {
  setup 1 "ac 90" 0; touch "$D/ctl/hold"; start
  expect "1 " "an earlier helper left sleep disabled: hold applied"
  touch "$D/ctl/release"; finished 0
  expect "0 " "release: normal sleep, not the stale hold, no sleepnow" 0
}
s03_release_lid_shut() {
  setup 0 "ac 90" 1; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  touch "$D/ctl/release"; finished 0
  expect "0 sleepnow " "release with the lid shut: sleeps" 0
}
s15_lid_shut_at_a_desk() {
  setup 0 "ac 90" 1; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  touch "$D/ctl/desk"; rm "$D/ctl/hold"
  expect "0 " "hold dropped, in use on another display: no sleepnow"
  touch "$D/ctl/sleep"
  expect "sleepnow " "asked for: sleeps all the same"
  sleep 0.5; touch "$D/ctl/hold"; expect "1 " "hold again"
  touch "$D/ctl/release"; finished 0
  expect "0 " "release: no sleepnow either" 0
}
s16_runs_from_a_copy() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"
  mkdir "$T/copy.1"; cp "$T/helper" "$T/copy.1/helper"
  start copy.1/helper
  expect "1 " "hold applied"
  check '[ ! -e "$T/copy.1" ]' "its copy is gone"
  check running "still running"
  touch "$D/ctl/release"; finished 0
  check '[ -e "$T/helper" ]' "and only the copy"
}
s17_pmset_fails_lid_shut() {
  setup 0 "ac 90" 1; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  put fail 5; rm "$D/ctl/hold"
  expect "0 0 0 0 0 0 sleepnow " "lets go at the second try, and still sleeps"
  touch "$D/ctl/hold"; sleep 1; expect "1 " "hold again"
  put state 0; put fail 4
  expect "1 1 1 1 1 " "putting it back fails: tried again at the next tick"
  check '[ "$(cat "$D/state")" = 1 ]' "holding in the end"
}
s04_signals() {
  setup 0 "ac 90" 1
  for sig in TERM INT HUP; do
    touch "$D/ctl/hold"; start
    expect "1 " "hold applied"
    kill -$sig "$HELPER"; finished 0
    expect "0 " "$sig mid-hold with the lid shut: normal sleep, no sleepnow" 0
  done
}
s05_sleep_request() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  rm "$D/ctl/hold"; touch "$D/ctl/sleep"
  expect "0 sleepnow " "hold dropped and sleep asked for: sleeps once"
  check '[ ! -e "$D/ctl/sleep" ]' "request taken"
  sleep 0.5; touch "$D/ctl/sleep"
  expect "sleepnow " "asked again without a hold: only sleeps"
  touch "$D/ctl/hold"
  expect "1 " "back: hold resumes"
  touch "$D/ctl/sleep"
  expect "0 sleepnow " "asked with the hold still there: released for the sleep" 0.1
  expect "1 " "and the hold is back once it's over"
  put lid 1; rm "$D/ctl/hold"; sleep 0.1; touch "$D/ctl/sleep"
  expect "0 sleepnow " "lid shut, request just after the drop: still only one sleep"
  mkdir "$D/ctl/sleep"
  expect "" "a directory called sleep is no request"
  check running "still running"
}
s06_app_already_gone() {
  setup 1 "ac 90" 1; touch "$D/ctl/hold"; quit_app; start; finished 0
  expect "0 " "app gone before it started: only normal sleep" 0
}
s07_directory_deleted() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  rm -rf "$D/ctl"; finished 0
  # Losing the hold and losing the directory can be one event or two.
  check '[ "$(tail -n +2 "$D/calls" | sort -u)" = "-a disablesleep 0" ]' "directory deleted: normal sleep"
}
s08_directory_moved() {
  setup 0 "ac 90" 1; touch "$D/ctl/hold"; start
  expect "1 " "hold applied"
  mv "$D/ctl" "$D/elsewhere"; finished 0
  expect "0 sleepnow " "directory moved away: same as the app being gone" 0
}
s09_rapid_toggling() {
  setup 0 "ac 90" 0; start
  expect "0 " "no hold at the start: makes sure sleep is on"
  i=0; while [ $i -lt 100 ]; do : >"$D/ctl/hold"; rm "$D/ctl/hold"; i=$((i + 1)); done
  : >"$D/ctl/hold"; sleep 1
  check '[ "$(cat "$D/state")" = 1 ]' "100 toggles ending in a hold: holding"
  i=0; while [ $i -lt 100 ]; do : >"$D/ctl/hold"; rm "$D/ctl/hold"; i=$((i + 1)); done
  sleep 1
  check '[ "$(cat "$D/state")" = 0 ]' "100 toggles ending without: not holding"
  check '[ "$(wc -l <"$D/calls")" -le 402 ]' "no more than one call per toggle"
  check running "still running"
}
s10_planted_symlinks() {
  setup 0 "ac 90" 0; echo precious >"$D/victim"
  ln -s "$D/victim" "$D/ctl/hold"
  ln -s "$D/made-by-root" "$D/ctl/reapplied"
  ln -s "$D/made-by-root" "$D/ctl/failsafe"
  start
  expect "0 " "a symlink called hold is no hold"
  rm "$D/ctl/hold"; touch "$D/ctl/hold"
  expect "1 " "a real one is"
  ln -s "$D/made-by-root" "$D/ctl/failsafe"
  put state 0
  expect "1 " "hold put back"
  put batt "battery 3"
  expect "0 " "failsafe"
  check '[ ! -e "$D/made-by-root" ] && [ "$(cat "$D/victim")" = precious ]' "no symlink followed"
  ln -s "$D/victim" "$D/ctl/sleep"
  expect "sleepnow " "a symlink called sleep is removed"
  check '[ -f "$D/victim" ]' "and not its target"
}
s11_refused() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"
  chmod 775 "$D/ctl"; start; finished 77
  chmod 757 "$D/ctl"; start; finished 77
  chmod 755 "$D/ctl"; mv "$D/ctl" "$D/real"
  ln -s "$D/real" "$D/ctl"; start; finished 77
  rm "$D/ctl"; touch "$D/ctl"; start; finished 77
  rm "$D/ctl"; start; finished 77
  for args in "relative $APP" "/usr $APP" "$D/real 1" "$D/real 0" "$D/real -5" "$D/real 12x" "$D/real" ""; do
    # shellcheck disable=SC2086
    HELPER_TEST_DIR="$D" "$T/helper" $args 2>/dev/null; code=$?
    [ $code = 64 ] || [ $code = 77 ]; result $? "refuses [$(echo "$args" | sed "s#$D/##; s#$APP#pid#")]" "exit $code"
  done
  expect "" "none of them touched the setting" 0
}
s12_pmset_fails() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"; put fail 2; start
  expect "1 1 1 " "pmset fails twice: third try holds"
  put fail 5; rm "$D/ctl/hold"
  expect "0 0 0 0 0 0 " "fails five times: goes on at the next tick"
  check '[ "$(cat "$D/state")" = 0 ]' "normal sleep in the end"
  touch "$D/ctl/hold"; expect "1 " "hold applied"
  put fail 9; touch "$D/ctl/release"; finished 0
  check '[ "$(cat "$D/state")" = 0 ]' "fails nine times on the way out: stays until sleep is back on"
}
s13_low_from_the_start() {
  setup 0 "battery 5" 1; touch "$D/ctl/hold"; start
  expect "0 " "battery low from the start: never holds, doesn't force sleep"
  check '[ -e "$D/ctl/failsafe" ]' "says so"
  rm "$D/ctl/failsafe"
  expect "" "nothing more to do"
  check '[ ! -e "$D/ctl/failsafe" ]' "says it once"
  put batt "battery 30"
  expect "1 " "charged enough: holds"
}
s14_detached() {
  setup 0 "ac 90" 0; touch "$D/ctl/hold"
  exec 7<"$D/calls" 8>"$D/leak"
  start release-build; finished 77
  start idle
  exec 7<&- 8>&-
  sleep 1
  check '! lsof -a -p "$HELPER" -d 7,8 | grep -q leak' "inherited files closed"
  check '[ "$(lsof -a -p "$HELPER" -d 0-2 -Fn | grep -c /dev/null)" = 3 ]' "stdin, stdout and stderr on /dev/null"
  check '[ "$(lsof -a -p "$HELPER" -d cwd -Fn | grep -c "^n/$")" = 1 ]' "working directory is /"
  check '[ "$(ps -o pgid= -p "$HELPER" | tr -d " ")" = "$HELPER" ]' "has its own session"
  sleep 10
  echo "note  after 10 s holding: $(footprint -p "$HELPER" 2>/dev/null | sed -n 's/.*Footprint: \([^(]*\).*/\1/p' | head -1)footprint, $(ps -o rss= -p "$HELPER" | tr -d ' ') KB resident, $(ps -o time= -p "$HELPER" | tr -d ' ') CPU (real battery, lid and registry readings)"
}

check '! strings "$T/release-build" | grep -qi -e HELPER_TEST -e getenv' "release build has no test hooks" >"$T/00.out"
SCENARIOS=$(sed -n 's/^\(s[0-9][0-9]_[a-z_]*\)() {$/\1/p' "$0")
WAIT=""
for s in $SCENARIOS; do
  (
    trap - EXIT
    D=$T/$s; mkdir "$D"
    $s
    [ ! -s "$D/stderr" ] || { echo "FAIL  sanitizer:"; cat "$D/stderr"; }
  ) >"$T/$s.out" 2>&1 &
  WAIT="$WAIT $!"
done
# shellcheck disable=SC2086
wait $WAIT

cat "$T/00.out"
for s in $SCENARIOS; do echo; echo "$s" | tr _ ' '; cat "$T/$s.out"; done
ok=$(cat "$T"/*.out | grep -c '^ok ')
bad=$(cat "$T"/*.out | grep -c '^FAIL ')
echo; echo "$ok ok, $bad failed; release build $(stat -f %z "$T/release-build") bytes"
[ "$bad" = 0 ]
