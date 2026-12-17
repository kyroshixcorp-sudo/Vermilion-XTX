#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# link.sh [repo]
# Linux cross-build of the real VermilionBoot.kext and VermilionAccel.kext
# Mach-O bundle payloads using Clang + LLD. This does NOT create a loadable
# Apple KEXT: LLD emits MH_BUNDLE, not MH_KEXT_BUNDLE, and no codesign/kmutil
# validation is performed.
#
# Environment:
#   MKSDK=<MacKernelSDK>           default: <repo>/deps/MacKernelSDK
#   LLVM_BIN=<LLVM bin directory>  optional; auto-detects the user's LLVM 23 path
#   MACOSX_VERSION=26.7.1          Mach-O target version
#   PHX_VKBD=1                     enable the optional virtual keyboard define
#   OUT=<output directory>         default: <repo>/build/linux-kext-link
#
# The script never edits source files or the SDK. It refuses to overwrite OUT.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
R=$(cd -- "${1:-$HERE/../../..}" && pwd)
MKSDK=${MKSDK:-"$R/deps/MacKernelSDK"}
MACOSX_VERSION=${MACOSX_VERSION:-26.7.1}
OUT=${OUT:-"$R/build/linux-kext-link"}

# This path was used by the reported workstation; users can override LLVM_BIN.
if [[ -n "${LLVM_BIN:-}" ]]; then
  PATH="$LLVM_BIN:$PATH"
  export PATH
elif [[ -x "$HOME/.local/tools/LLVM-23.1.7-Linux-X64/bin/clang++" ]]; then
  PATH="$HOME/.local/tools/LLVM-23.1.7-Linux-X64/bin:$PATH"
  export PATH
fi

fail() { printf 'link.sh: ERROR: %s\n' "$*" >&2; exit 2; }
info() { printf '\n========== %s ==========\n' "$*"; }

command -v clang >/dev/null 2>&1 || fail "clang not found (set LLVM_BIN or add LLVM to PATH)"
command -v clang++ >/dev/null 2>&1 || fail "clang++ not found (set LLVM_BIN or add LLVM to PATH)"
command -v ld64.lld >/dev/null 2>&1 || fail "ld64.lld not found (set LLVM_BIN or add it to PATH)"
command -v llvm-lipo >/dev/null 2>&1 || fail "llvm-lipo not found (required to thin universal SDK archives)"
command -v python3 >/dev/null 2>&1 || fail "python3 not found"

CLANG=$(command -v clang)
CLANGXX=$(command -v clang++)
LIPO=$(command -v llvm-lipo)
TARGET="x86_64-apple-macosx${MACOSX_VERSION}"

BOOT="$R/src/vermilion-boot"
ACCEL="$R/src/vermilion-accel"
[[ -d "$MKSDK/Headers" ]] || fail "MacKernelSDK headers not found: $MKSDK/Headers (set MKSDK)"
[[ -f "$BOOT/PhxBringup.cpp" && -f "$BOOT/kmod_info.c" ]] || fail "VermilionBoot sources missing under $BOOT"
[[ -f "$BOOT/phx_c3_image.inc" ]] || fail "real phx_c3_image.inc is missing; this script will not substitute a dummy firmware header"
[[ -f "$BOOT/Info.plist" && -f "$ACCEL/Info.plist" ]] || fail "one or both KEXT Info.plist files are missing"
[[ -f "$ACCEL/accel/nvrm-accel.cpp" ]] || fail "VermilionAccel sources missing under $ACCEL"

# Prefer x86_64 SDK libraries; fall back to the universal directory and thin
# fat archives into the private temporary workspace (never modify the SDK).
find_archive() {
  local name=$1
  if [[ -f "$MKSDK/Library/x86_64/$name" ]]; then
    printf '%s\n' "$MKSDK/Library/x86_64/$name"
  elif [[ -f "$MKSDK/Library/universal/$name" ]]; then
    printf '%s\n' "$MKSDK/Library/universal/$name"
  else
    fail "SDK archive not found: $name under Library/x86_64 or Library/universal"
  fi
}

KMOD_SRC=$(find_archive libkmod.a)
KMODCXX_SRC=$(find_archive libkmodc++.a)

# OUT is made absolute and must not already exist; prevents accidental clobber.
OUT_PARENT=$(dirname -- "$OUT")
OUT_BASE=$(basename -- "$OUT")
mkdir -p -- "$OUT_PARENT"
OUT_PARENT=$(cd -- "$OUT_PARENT" && pwd)
OUT="$OUT_PARENT/$OUT_BASE"
[[ ! -e "$OUT" ]] || fail "output already exists; refusing to overwrite: $OUT (choose a fresh OUT= path)"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/vermilion-link.XXXXXX")
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT INT TERM
mkdir -p "$WORK/objects" "$WORK/libs" \
  "$WORK/stage/VermilionBoot.kext/Contents/MacOS" \
  "$WORK/stage/VermilionAccel.kext/Contents/MacOS"

thin_x86_64() {
  local src=$1 dst=$2 label=$3 archinfo
  archinfo=$("$LIPO" -info "$src" 2>&1) || fail "llvm-lipo could not inspect $label: $archinfo"
  if grep -q 'Architectures in the fat file' <<<"$archinfo"; then
    grep -q 'x86_64' <<<"$archinfo" || fail "$label has no x86_64 slice: $archinfo"
    "$LIPO" "$src" -thin x86_64 -output "$dst"
    printf 'thinned %s to x86_64\n' "$label"
  else
    grep -q 'x86_64' <<<"$archinfo" || fail "$label is not an x86_64 archive: $archinfo"
    cp -- "$src" "$dst"
    printf 'copied x86_64 %s\n' "$label"
  fi
}

info "TOOLCHAIN / TARGET"
printf 'Repository: %s\nSDK:        %s\nTarget:     %s\nclang:      %s\nclang++:    %s\nld64.lld:   %s\n' \
  "$R" "$MKSDK" "$TARGET" "$CLANG" "$CLANGXX" "$(command -v ld64.lld)"
"$CLANGXX" --version | head -n 1

info "SDK ARCHIVES"
thin_x86_64 "$KMOD_SRC" "$WORK/libs/libkmod.a" libkmod.a
thin_x86_64 "$KMODCXX_SRC" "$WORK/libs/libkmodc++.a" libkmodc++.a

# Keep paths reproducible and out of __FILE__/debug path strings.
PFX=("-ffile-prefix-map=$R=/vermilion" "-fdebug-prefix-map=$R=/vermilion" \
     "-ffile-prefix-map=$HOME=/build" "-fdebug-prefix-map=$HOME=/build")
VKBD=()
if [[ "${PHX_VKBD:-0}" == 1 ]]; then VKBD=(-DPHX_VKBD); fi

info "COMPILE: VERMILIONBOOT"
"$CLANG" -target "$TARGET" -mkernel -fno-builtin -fno-common -nostdinc \
  -I"$MKSDK/Headers" -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT \
  -Os -Wall "${VKBD[@]}" "${PFX[@]}" -x c \
  -c "$BOOT/kmod_info.c" -o "$WORK/objects/kmod_info.o"

"$CLANGXX" -target "$TARGET" -mkernel -fno-builtin -fno-common -nostdinc \
  -I"$MKSDK/Headers" -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT \
  -Os -Wall "${VKBD[@]}" "${PFX[@]}" -std=c++17 -fapple-kext \
  -fno-rtti -fno-exceptions -c "$BOOT/PhxBringup.cpp" \
  -o "$WORK/objects/PhxBringup.o"

info "LINK: VERMILIONBOOT"
# Apple's -kext and -lcc_kext are intentionally not passed: this Linux LLD
# path does not implement -kext, and this SDK has no libcc_kext.a.
"$CLANGXX" -target "$TARGET" -fuse-ld=lld -nostdlib \
  -bundle -undefined dynamic_lookup \
  "$WORK/objects/kmod_info.o" "$WORK/objects/PhxBringup.o" \
  "$WORK/libs/libkmod.a" \
  -o "$WORK/stage/VermilionBoot.kext/Contents/MacOS/VermilionBoot"
cp -- "$BOOT/Info.plist" "$WORK/stage/VermilionBoot.kext/Contents/Info.plist"

info "COMPILE: VERMILIONACCEL"
ACCEL_COMMON=(
  -target "$TARGET" -fapple-kext -mkernel -nostdinc
  -I"$MKSDK/Headers" -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
  -std=c++17 -fno-rtti -fno-exceptions -fno-builtin -fno-common -O2
  "${PFX[@]}"
)
ACCEL_WARN=(-Wall -Wno-unused-parameter -Wno-inconsistent-missing-override)
"$CLANGXX" "${ACCEL_COMMON[@]}" -I"$ACCEL" -I"$ACCEL/accel" \
  -I"$ACCEL/accel/iofam" -I"$ACCEL/accel/re" -DNMX_ACCEL -DNM_TAHOE -DPHX_FB \
  "${ACCEL_WARN[@]}" -Wno-unused-function -Wno-unused-variable \
  -c "$ACCEL/accel/nvrm-accel.cpp" -o "$WORK/objects/accel.o"

for unit in phxfb phxagdc phxsurfmap_k phxrotate_k; do
  "$CLANGXX" "${ACCEL_COMMON[@]}" -I"$ACCEL" "${ACCEL_WARN[@]}" \
    -c "$ACCEL/accel/$unit.cpp" -o "$WORK/objects/$unit.o"
done

info "LINK: VERMILIONACCEL"
"$CLANGXX" -target "$TARGET" -fuse-ld=lld -nostdlib \
  -bundle -undefined dynamic_lookup \
  "$WORK/objects/accel.o" \
  "$WORK/objects/phxfb.o" "$WORK/objects/phxagdc.o" \
  "$WORK/objects/phxsurfmap_k.o" "$WORK/objects/phxrotate_k.o" \
  "$WORK/libs/libkmodc++.a" "$WORK/libs/libkmod.a" \
  -o "$WORK/stage/VermilionAccel.kext/Contents/MacOS/VermilionAccel"
cp -- "$ACCEL/Info.plist" "$WORK/stage/VermilionAccel.kext/Contents/Info.plist"

info "MACH-O IDENTIFICATION"
python3 - "$WORK/stage/VermilionBoot.kext/Contents/MacOS/VermilionBoot" \
  "$WORK/stage/VermilionAccel.kext/Contents/MacOS/VermilionAccel" <<'PY'
import struct, sys
for path in sys.argv[1:]:
    with open(path, 'rb') as f:
        h = f.read(32)
    if len(h) != 32:
        raise SystemExit(f"invalid/truncated Mach-O: {path}")
    magic = struct.unpack_from('<I', h)[0]
    if magic != 0xFEEDFACF:
        raise SystemExit(f"not little-endian 64-bit Mach-O: {path} (magic=0x{magic:08x})")
    _, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack('<IiiIIIII', h)
    kinds = {8: 'MH_BUNDLE', 11: 'MH_KEXT_BUNDLE'}
    kind = kinds.get(filetype, f'unknown filetype {filetype}')
    print(f'{path}: cputype=0x{cputype & 0xffffffff:08x} filetype={kind} ({filetype}) ncmds={ncmds}')
    if cputype != 0x01000007:
        raise SystemExit(f"unexpected CPU type (expected x86_64): {path}")
    if filetype != 8:
        raise SystemExit(f"unexpected LLD output type (expected MH_BUNDLE=8): {path}")
PY

cat > "$WORK/stage/BUILD-STATUS.txt" <<STATUS
Vermilion-XTX Linux cross-link result
=====================================
Target: $TARGET
Compiler: $($CLANGXX --version | head -n 1)
Linker mode: Clang -fuse-ld=lld (Mach-O bundle mode)
SDK: $MKSDK

Artifacts:
- VermilionBoot.kext: Mach-O MH_BUNDLE (8)
- VermilionAccel.kext: Mach-O MH_BUNDLE (8)

LIMITATIONS:
- These are unsigned MH_BUNDLE artifacts, NOT MH_KEXT_BUNDLE (11).
- Apple's linker -kext mode was not used; Linux LLD does not implement it.
- -lcc_kext was omitted because libcc_kext.a is absent from this SDK.
- No codesign/ad-hoc signing was performed.
- No kmutil, kernel collection, or macOS loadability validation was performed.
- Do NOT install these bundles into the ESP or treat them as loadable KEXTs.
STATUS

# Atomic-ish publication: only create a previously absent output directory.
[[ ! -e "$OUT" ]] || fail "output appeared during build; refusing to overwrite: $OUT"
mkdir -p -- "$(dirname -- "$OUT")"
cp -a -- "$WORK/stage" "$OUT"

info "RESULT"
printf 'Output: %s\n' "$OUT"
printf 'Status: %s/BUILD-STATUS.txt\n' "$OUT"
printf '\nBuild finished: Mach-O bundles created; NOT signed, NOT KEXTBUNDLE, NOT load-validated.\n'
