#!/bin/bash
# SPDX-License-Identifier: MIT
# check.sh [repo] [-k|-h|-m] [-a]: run every offline check the fork documents, on Linux or macOS, and report what
# passed, what failed and what could not run (with the reason). Nothing is hidden: a check that cannot run is
# reported as SKIP, never silently dropped, and never counted as passed.
#   [-k]  kcheck.sh — compiles both kexts against MacKernelSDK (needs clang++ and MacKernelSDK)
#   [-h]  the host C++ suites (recover, faultdef, edidsrc, pidcap, ptcap, vmflush, vcnstuck) via hostsuite.sh
#   [-m]  the mock suites that need no system shims: alltest.sh, b15test.sh, m7test.sh, dettest.sh,
#         wm144_guard_test.sh, kaudit_low_test.sh, linux-diag/test.sh
#   [-a]  also run the root-only mock runners (tests/mock/run.sh, unsafe_mut.sh); needs sudo install-shims.sh
#   no option  = all of the above, plus SKIP reports for anything that cannot run
# Exit: 0 iff every suite that ran passed (SKIP is not a failure: it means "not verified", which the caller should
# know about). The summary always prints the counts.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
R=""
if [ $# -gt 0 ]; then
  case "$1" in
    -*) ;;
    *) R=$(cd "$1" && pwd); shift ;;
  esac
fi
[ -n "$R" ] || R=$(cd "$HERE/../../.." && pwd)
MODE=all; INCLUDE_ROOT=0
for a in "$@"; do
  case "$a" in
    -k) MODE=kcheck ;;
    -h) MODE=host ;;
    -m) MODE=mock ;;
    -a) INCLUDE_ROOT=1 ;;
    --help) echo "usage: check.sh [repo] [-k|-h|-m] [-a]"; exit 0 ;;
    *) echo "check.sh: unknown option: $a" >&2; exit 2 ;;
  esac
done
TMP_ROOT=${TMPDIR:-/tmp}
CACHE="$TMP_ROOT/phx-check-$$"
BIN_="$CACHE/bin"; SHIM_="$CACHE/shim"
mkdir -p "$BIN_" "$SHIM_"

# BSD `sed -i ''` shim for the mock suites on Linux (macOS ships BSD sed itself).
cat > "$SHIM_/sed" <<'EOF'
#!/bin/sh
if [ "${1:-}" = -i ] && [ "${2+set}" = set ] && [ -z "$2" ]; then shift 2; exec /bin/sed -i "$@"; fi
exec /bin/sed "$@"
EOF
chmod +x "$SHIM_/sed"

# xcrun is a pass-through (the macOS toolchain). clang++ points at a working compiler: clang++ when present, else
# g++ (ASan/UBSan); the compiler used is printed in front of every host C++ suite line.
if command -v clang++ >/dev/null; then
  CC=clang++; SHIM_CXX=
  echo "compiler: clang++ (macOS toolchain or clang)"
elif command -v g++ >/dev/null; then
  CC=g++; SHIM_CXX=1
  printf '#!/bin/sh\nexec "$@"\n' > "$BIN_/xcrun"
  printf '#!/bin/sh\nexec g++ "$@"\n' > "$BIN_/clang++"
  printf '#!/bin/sh\nexec gcc "$@"\n' > "$BIN_/clang"
  chmod +x "$BIN_/xcrun" "$BIN_/clang++" "$BIN_/clang"
  export PATH="$BIN_:$PATH"
  echo "compiler: g++ (no clang++: the host C++ suites build with g++ -fsanitize=address,undefined)"
else
  CC=""
fi

PASS=0; FAIL=0; SKIP=0
line() { echo "--- $*"; }
ok()  { echo "PASS  $*"; PASS=$((PASS+1)); }
bad() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }
skip(){ echo "SKIP  $*"; SKIP=$((SKIP+1)); }

run_kcheck() {
  # keep the g++ pass-throughs out of PATH: kcheck needs a real clang for the target SDK
  local saved="$PATH"; PATH="${PATH#$BIN_:}"
  command -v clang >/dev/null || { PATH="$saved"; skip "kcheck.sh (no clang: needs x86_64-apple-macosx support)"; return; }
  local mksdk="${MKSDK:-$R/deps/MacKernelSDK}"
  [ -d "$mksdk/Headers" ] || { skip "kcheck.sh (no MacKernelSDK at $mksdk; set MKSDK)"; return; }
  line "kcheck.sh — compile both kexts"
  if (cd "$R" && PATH="$PATH" bash "$HERE/kcheck.sh" "$R"); then PATH="$saved"; ok "kcheck.sh (both kexts, no warnings expected)"
  else PATH="$saved"; bad "kcheck.sh"; fi
}

run_hostsuite() {
  local suite=$1
  line "$suite"
  if [ -z "$CC" ]; then skip "$suite (no clang++ and no g++: no C++ compiler with the sanitizers)"; return; fi
  local out rc
  out=$(cd "$R" && env PHX_MOCK_TMP="$TMP_ROOT" PATH="$BIN_:$PATH" SUITE="$suite" bash "$HERE/hostsuite.sh" "$R" 2>&1); rc=$?
  local res; res=$(echo "$out" | grep -E '^RESULT:' | head -1)
  echo "$out" | tail -3 | sed 's/^/      /'
  if [ "$rc" = 0 ] && [ -n "$res" ]; then ok "$suite  $res"; else bad "$suite  rc=$rc  $res"; fi
}

run_mock() { # run_mock <label> <dir-or-file> <command...>
  local label=$1; shift
  line "$label"
  local out rc
  out=$(env PHX_MOCK_TMP="$TMP_ROOT" PATH="$BIN_:$SHIM_:$PATH" "$@" 2>&1); rc=$?
  local res; res=$(echo "$out" | grep -E '^(RESULT:|[0-9]+ passed|[0-9]+ caught)' | head -1)
  echo "$out" | tail -2 | sed 's/^/      /'
  if [ "$rc" = 0 ]; then ok "$label  $res"; else bad "$label  rc=$rc  $res"; fi
}

# ---- kcheck
if [ "$MODE" = kcheck ] || [ "$MODE" = all ]; then run_kcheck; fi

# ---- host C++ suites
if [ "$MODE" = host ] || [ "$MODE" = all ]; then
  for s in recover_test.sh faultdef_test.sh edidsrc_test.sh pidcap_test.sh ptcap_test.sh vmflush_test.sh vcnstuck_test.sh; do
    run_hostsuite "$s"
  done
fi

# ---- shim-free mock suites + build scenarios
if [ "$MODE" = mock ] || [ "$MODE" = all ]; then
  line "alltest.sh — scripts/build/all.sh scenarios"
  run_mock alltest.sh "$HERE/alltest.sh" "$R"
  for s in b15test.sh m7test.sh dettest.sh wm144_guard_test.sh kaudit_low_test.sh; do
    line "$s"
    run_mock "$s" bash "$R/tests/mock/$s"
  done
  line "linux-diag/test.sh — read-only collector"
  run_mock linux-diag bash "$R/tools/linux-diag/test.sh"
fi

# ---- root-only mock runners (opt-in, needs shims + root)
if [ "$INCLUDE_ROOT" = 1 ]; then
  line "root-only mock runners"
  if [ "$(id -u)" != 0 ]; then
    skip "run.sh / unsafe_mut.sh (not root: the scenarios they run need a root-owned fake root)"
  elif [ ! -x /usr/libexec/PlistBuddy ] || ! command -v plutil >/dev/null || ! command -v md5 >/dev/null; then
    skip "run.sh / unsafe_mut.sh (need the shims: sudo tools/dev/linux-check/install-shims.sh)"
  else
    for s in run.sh unsafe_mut.sh; do
      line "$s (via mock.sh)"
      run_mock "$s" bash "$HERE/mock.sh" "$R"
    done
  fi
fi

rm -rf "$CACHE"
echo "=== check.sh: $PASS passed, $FAIL failed, $SKIP skipped ==="
[ "$FAIL" = 0 ]
