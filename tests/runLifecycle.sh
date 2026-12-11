#!/usr/bin/env bash
set -u

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
BIN=bin/testLifecycle
OUTDIR=$(mktemp -d)
trap 'rm -rf "$OUTDIR"' EXIT

failures=0
note() { printf '%s\n' "$*"; }
fail() { failures=$((failures + 1)); note "FAIL: $*"; }
pass() { note "ok: $*"; }

expect_exit() {
  if [ "$2" = "0" ]; then
    if [ "$3" -eq 0 ]; then pass "$1 (exit 0)"; else fail "$1 (expected exit 0, got $3)"; fi
  else
    if [ "$3" -ne 0 ]; then pass "$1 (exit $3 != 0)"; else fail "$1 (expected nonzero exit)"; fi
  fi
}

expect_contains() {
  if grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1 (missing: $3)"; fi
}

expect_not_contains() {
  if grep -qF -- "$3" "$2"; then fail "$1 (unexpected: $3)"; else pass "$1"; fi
}

expect_count() {
  c=$(grep -cF -- "$4" "$2" || true)
  if [ "$c" = "$3" ]; then pass "$1 (count=$c)"; else fail "$1 (expected count $3, got $c: $4)"; fi
}

expect_marker() {
  case "$3" in
    present)
      if [ -f "$2" ]; then pass "$1 (marker present)"; else fail "$1 (marker missing)"; fi ;;
    absent)
      if [ ! -e "$2" ]; then pass "$1 (marker absent)"; else fail "$1 (marker still present)"; fi ;;
  esac
}

run_phase() {
  local out="$OUTDIR/$2.out"
  timeout 60 "$BIN" "$3" "$4" "$1" >"$out" 2>&1
  local code=$?
  expect_exit "$2" "$5" "$code"
  if [ "$code" -ne 0 ] && [ "$5" = "0" ]; then sed 's/^/    | /' "$out"; fi
}

cleanup_appdir() {
  local appdir
  appdir=$(dirname "$(dirname "$1")")
  case "$appdir" in
    "$HOME"/*) rm -rf "$appdir" ;;
    *) note "skip cleanup for unexpected path: $appdir" ;;
  esac
}

note "== building testLifecycle =="
if ! timeout 180 nim c -o:"$BIN" tests/testLifecycle.nim >"$OUTDIR/build.out" 2>&1; then
  sed 's/^/    | /' "$OUTDIR/build.out"
  note "FAIL: build failed"
  exit 1
fi
pass "build"

APPA="ellipse-lifecycle-a-$$-$RANDOM"
LOGA="$OUTDIR/a.log"; : >"$LOGA"
MARKERA=$("$BIN" printpath "$APPA" "$LOGA")
note "== set A ($APPA) =="
run_phase "$LOGA" "A1 fresh" fresh "$APPA" 0
expect_contains "A1 load ran" "$LOGA" "load phase=fresh"
expect_contains "A1 unload saved state" "$LOGA" "unload phase=fresh"
expect_not_contains "A1 reload not called on fresh start" "$LOGA" "reload-hook"
expect_marker "A1 reload-mode shutdown persisted request" "$MARKERA" present

run_phase "$LOGA" "A2 restored" restored "$APPA" 0
expect_contains "A2 reload ran after load" "$LOGA" "reload-hook phase=restored"
expect_contains "A2 reload restored saved value" "$LOGA" "reload-restored=41"
expect_contains "A2 loop saw restored value" "$LOGA" "restored-value=41"
expect_marker "A2 normal shutdown left no marker" "$MARKERA" absent

run_phase "$LOGA" "A3 plain" plain "$APPA" 0
expect_contains "A3 plain run checked no reload" "$LOGA" "plain-checked"
expect_count "A3 reload consumed exactly once" "$LOGA" 1 "reload-hook"

mkdir -p "$(dirname "$MARKERA")"
printf 'garbage\n' >"$MARKERA"
run_phase "$LOGA" "A4 corrupt marker" plain "$APPA" 0
expect_count "A4 corrupt marker ignored, no reload" "$LOGA" 1 "reload-hook"
expect_marker "A4 corrupt marker cleared" "$MARKERA" absent
cleanup_appdir "$MARKERA"

APPB="ellipse-lifecycle-b-$$-$RANDOM"
LOGB="$OUTDIR/b.log"; : >"$LOGB"
MARKERB=$("$BIN" seedmarker "$APPB" "$LOGB")
note "== set B ($APPB) =="
expect_marker "B0 seeded marker" "$MARKERB" present
run_phase "$LOGB" "B1 reloadFails" reloadFails "$APPB" nonzero
expect_contains "B1 reload ran" "$LOGB" "reload-hook phase=reloadFails"
expect_not_contains "B1 unload not called after reload failure" "$LOGB" "unload phase=reloadFails"
expect_marker "B1 marker consumed before reload" "$MARKERB" absent
run_phase "$LOGB" "B2 plain after reload failure" plain "$APPB" 0
expect_count "B2 no crash loop: reload not retried" "$LOGB" 1 "reload-hook"
cleanup_appdir "$MARKERB"

APPC="ellipse-lifecycle-c-$$-$RANDOM"
LOGC="$OUTDIR/c.log"; : >"$LOGC"
MARKERC=$("$BIN" printpath "$APPC" "$LOGC")
note "== set C ($APPC) =="
run_phase "$LOGC" "C1 unloadFails" unloadFails "$APPC" nonzero
expect_contains "C1 unload ran and failed" "$LOGC" "unload phase=unloadFails"
expect_marker "C1 no marker after failed unload" "$MARKERC" absent
run_phase "$LOGC" "C2 plain after unload failure" plain "$APPC" 0
expect_count "C2 reload not called" "$LOGC" 0 "reload-hook"
cleanup_appdir "$MARKERC"

APPD="ellipse-lifecycle-d-$$-$RANDOM"
LOGD="$OUTDIR/d.log"; : >"$LOGD"
MARKERD=$("$BIN" seedmarker "$APPD" "$LOGD")
note "== set D ($APPD) =="
run_phase "$LOGD" "D1 loadFails" loadFails "$APPD" nonzero
expect_contains "D1 load ran" "$LOGD" "load phase=loadFails"
expect_not_contains "D1 unload not called after load failure" "$LOGD" "unload phase=loadFails"
expect_not_contains "D1 reload not called after load failure" "$LOGD" "reload-hook"
expect_marker "D1 marker retained for next launch" "$MARKERD" present
cleanup_appdir "$MARKERD"

if [ "$failures" -ne 0 ]; then
  note "lifecycle-test: $failures FAILURES"
  exit 1
fi
note "lifecycle-test: all phases passed"
