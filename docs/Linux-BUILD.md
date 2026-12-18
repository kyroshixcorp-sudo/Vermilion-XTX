# Linux build: two pipelines for the kexts

Two Linux-side pipelines exist for VermilionBoot.kext and VermilionAccel.kext, and they are **not** the same
artifact. This document records both, what each one proves, and what it does not.

**Structurally produced KEXT ≠ yet-validated KEXT.** Neither pipeline produces a kext that is signed, kernel-validated
or loaded in XNU; those require a macOS side (Apple ld64, `codesign`, `kmutil`, and a test boot). Neither pipeline's
output is yet installable on the RX 7900 XTX: installation is conditional on macOS-side build, signature, kmutil /
Kernel Collection acceptance and load validation. Absence of validation is not evidence of failure — it is the pending
Apple-side step.

## The macOS pipeline (the real one)

`scripts/build/kext.sh` / `accel.sh` (see [BUILD.md](BUILD.md)). Needs macOS, Command Line Tools and an Apple
`ld64` with `-kext` and ad-hoc signing (`codesign -fs -`). This is the path to a loadable artifact, and is the only
path that is signed and kernel-validated. This document does not cover it.

## Pipeline 1: Linux cross-link (experimental, commit `7943e88`)

`tools/dev/linux-check/link.sh` (commit `7943e88`, "linux cross-link: tools/dev/linux-check/link.sh").

- **Toolchain:** official LLVM 23.1.7 tarball (Linux x86_64, commit `6532c21545b74e8dbc62183785d397da73e2442e`).
- **Mode:** `-fuse-ld=lld`, `-bundle` (Mach-O bundle mode), `-target x86_64-apple-macosx26.7.1`.
- **SDK:** `deps/MacKernelSDK` (git-ignored), thinned with `llvm-lipo` to x86_64.
- **Output:** `build/linux-kext-link/VermilionBoot.kext` (530,528 bytes, sha256 `ba6e774c941e83662aa94980045af853df5651c3d3baee4a702836ecda9c1366`) and `VermilionAccel.kext` (423,600 bytes, sha256 `520e39bb3147c1d032e0389c0b9937ef5d556b0c6c2f2e334e4fd4317302444a`).
- **Result:** both artifacts are `MH_BUNDLE (8)`, 12 load commands, `flags 0x85`. No `__mod_init_func`, no kernel-specific
  external/local relocations; they carry chained fixups, an exports trie and a large indirect symbol table instead
  (the bundle model, not the kext model). **Do not treat these as loadable kexts** — they are an experimental cross-link. `build/linux-kext-link/BUILD-STATUS.txt` repeats this limit in full.

`tools/dev/linux-check/link.sh` is read-only on the repo, refuses to overwrite an existing output, and does not claim
that the artifacts are loadable kexts.

**Nothing in the repo was changed by this pipeline.**

## Pipeline 2: experimental patched LLVM (PR #204805)

**PR:** `llvm/llvm-project#204805` — "[lld-macho][clang][llvm-objcopy] Add x86_64 kext bundle support"
(author VisualEhrmanntraut; x86_64 only; open, not merged — one approved review from oskarwirga on 2026-11-03,
partial review from jh7370 on 2026-11-04, "requested changes" from drodriguez on 2026-11-11 with 4 open comments;
branch `apple-kext`). Arm64e is explicitly out of scope in the review
(authenticated pointer relocations, `__auth_got`/`__auth_stubs`, `__TEXT_EXEC`, `LC_SEGMENT_SPLIT_INFO`,
arm64e chained fixups).

The patched LLVM does **not** ship in the official LLVM 23.1.7 tarball (commit `6532c21545b74e8dbc62183785d397da73e2442e`
does not contain it). It was built from source, isolated under `/home/kyox/Work/`, not inside the repo:

- Source: `/home/kyox/Work/llvm-project-kext` (clone of `VisualEhrmanntraut/llvm-project`, branch `apple-kext`,
  commit `c5846d750b371ff59d7fea7466948bb542fc7a61`).
- Build: `/home/kyox/Work/llvm-kext-build` (clang 24.0.0git, lld 24.0.0, `llvm-objcopy`; built with `make clang lld llvm-objcopy`
  after `-DCLANG_ENABLE_CIR=OFF` to avoid pulling MLIR).
- Pipeline script (read-only repo, isolated OUT dir, REFUSE-OVERWRITE): `/home/kyox/Work/llvm-kext-test/build-vermilion.sh`.
  A minimal sanity test lives next to it: `/home/kyox/Work/llvm-kext-test/minimal.cpp`.

Key invariants of the patched toolchain (from the PR):

- `-kext` is an output type of its own (`MH_KEXT_BUNDLE (11)`); `-fapple-kext` is the clang frontend flag that injects
  `-kext` without `crt`/`-lSystem` (no `-bundle_loader`, `-flat_namespace`, `-private_bundle`).
- External and local relocations are emitted (`extreloff`/`locreloff`) in place of chained fixups;
  `LC_DYLD_CHAINED_FIXUPS` and `LC_DYLD_EXPORTS_TRIE` are disabled for kexts. `__got` is a plain `S_REGULAR` section
  inline in `__DATA` (not the bundle's non-lazy symbol-pointer scheme). `LC_FUNCTION_STARTS` and `LC_DATA_IN_CODE` are
  also disabled. Note that the emitted output still carries a small indirect symbol table (boot: 11 entries, accel: 51)
  — that is an implementation detail, not a structural requirement, and it differs from Apple ld64 output (no indirect
  table there).
- `-fuse-ld=ld64.lld` is **not** a valid linker name in the patched toolchain; use `-fuse-ld=lld`.
- `llvm-objcopy` (with the patch) refuses to strip symbols referenced by external relocations — a direct check that
  survives stripping on a real kext.
- Use `-fapple-kext`, not `-kext`, to compile the source units and link (there is no standalone `-kext` driver flag
  in clang).

### What this pipeline produces in the real kexts

| Artifact | Filetype | Load commands | sizeofcmds | Symbols | nlocalsym | iextdefsym | nextdefsym | iundefsym | nundefsym |
|---|---|---|---|---|---|---|---|---|---|
| VermilionBoot | MH_KEXT_BUNDLE (11) | 6 | 1224 | 1295 | 601 | 601 | 279 | 880 | 415 |
| VermilionAccel | MH_KEXT_BUNDLE (11) | 6 | 1144 | 2078 | 483 | 483 | 612 | 1095 | 983 |

| Artifact | extreloff / nextrel | locreloff / nlocrel | indirectsymoff / nindirectsyms | sizeofcmds |
|---|---|---|---|---|
| VermilionBoot | 462712 / 2402 | 430080 / 1489 | 481928 / 11 | 1224 |
| VermilionAccel | 279144 / 7035 | 237568 / 1041 | 335424 / 51 | 1144 |

Sections produced:

- VermilionBoot: `__TEXT` (__text, __cstring, __const, __literals) → `__DATA` (__data, __const, `__mod_init_func` (1 entry), `__mod_term_func` (1 entry), `__got`, __bss, __common) → `__LINKEDIT` → `LC_SYMTAB` → `LC_DYSYMTAB` → `LC_UUID` (boot UUID `4C4C4458-5555-3144-A1BB-29BBE2DDD60C`).
- VermilionAccel: `__TEXT` (__text, __cstring, __const, __const) → `__DATA` (__const, __data, `__mod_init_func` (3 entries), `__mod_term_func` (3 entries), `__got`, __bss, __common) → `__LINKEDIT` → `LC_SYMTAB` → `LC_DYSYMTAB` → `LC_UUID` (accel UUID `4C4C44F6-5555-3144-A142-298AFF2DEC62`).

`__mod_init_func` addresses (verified by symbol table lookup):

- Boot: `0x3a288` → `__GLOBAL__sub_I_PhxBringup.cpp` (one translation unit with `OSDefineMetaClassAndStructors`).
- Accel: `0x10700` → `__GLOBAL__sub_I_nvrm_accel.cpp`, `0x1c910` → `__GLOBAL__sub_I_phxfb.cpp`, `0x1e030` → `__GLOBAL__sub_I_phxagdc.cpp`.

`__mod_term_func` addresses:

- Boot: `0x3a31b` → `__GLOBAL__D_a`.
- Accel: `0x10a10` → `__GLOBAL__D_a`, `0x1c950` → `__GLOBAL__D_a`, `0x1e070` → `__GLOBAL__D_a`.

Binary sizes and SHA-256 (from that pipeline, copied verbatim to `build/linux-kext-link/` is not done — the patched
output lives outside the repo, at `/home/kyox/Work/llvm-kext-build/kext-output/`):

| Artifact | Size | SHA-256 |
|---|---|---|
| VermilionBoot.kext/Contents/MacOS/VermilionBoot | 526,856 bytes | `cebeea397cf6ca25d1ff35d04f33b21ca4b096e7c5896f93004162b181d208ae` |
| VermilionAccel.kext/Contents/MacOS/VermilionAccel | 416,688 bytes | `fcdc15ae650abbb11550defe832534820fe3bbafd9634cd4ee0975a10f4d9195` |

Sections and load-command shape agree with the Apple ld64-produced reference (WhateverGreen, also MH_KEXT_BUNDLE / 6
load commands / flags 0x85), with two visible small differences:

- `__literals` appears in `__TEXT` (boot) and the internal section order of `__DATA` differs slightly — Apple ld64
  emits `__text`/`__cstring`/`__const` and `__got`/`__mod_init_func`/`__mod_term_func`/`__const`/`__data`/`__common`/`__bss`.
- A small indirect symbol table is present in the patched output (boot: 11 entries, accel: 51 entries) where the
  reference has none (`indirectsymoff 0`).

These are structural, not functional. The `flags 0x85` (`MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL`) on both is a header
correspondence — it validates neither the binding mechanism nor the loading path. `MH_NOUNDEFS` must not be documented
as dynamic binding.

### llvm-objcopy protection (tested)

Running the patched `llvm-objcopy --strip-all` on both artifacts fails with exit 1 and a message that lists every
symbol referenced by external relocations (hundreds of names, all external references), and produces no output file
for either artifact. This is the `checkExternalRelocationSymbols` guard added in the PR — it is what keeps a kext
from being stripped in a way that would corrupt kernel-bound symbols.

## What is NOT proven (and never must be)

- **Signature**: not performed. No Apple certificates on Linux. Neither output is codesigned.
- **Validated as loadable / proven in XNU**: not performed. Absence of validation is not evidence of failure;
  the pending Apple-side steps are signing, `kmutil` / Kernel Collection acceptance and an actual XNU load/test boot.
  No `ioreg`, no checks against macOS Tahoe 26.7.1 hardware.
- **Kernel validation**: not performed. No `kmutil`, no kernel collection build.
- **Alive or working driver on RX 7900 XTX**: not claimed. No hardware result is recorded for either kext.
- **Merge status of PR #204805**: it remains open; the experimental LLVM must not be mistaken for an upstream LLVM
  release.

## This document must not be read as "installed"

Neither pipeline produces a **signed, validated or installable** KEXT. Pipeline 2 produces a **structurally valid
x86_64 MH_KEXT_BUNDLE with C++ static initializers registered** — the same Mach-O family as Apple ld64 output — that is
**not yet validated as loadable or installable on macOS**: the signature, kmutil / Kernel Collection acceptance and
load validation remain pending. The intended first step is macOS-side verification and a test boot. Pipeline 1 is an experimental cross-link tool used for development,
not for shipping.

The repository (commit `7943e88`) and its build docs are unchanged by this document. This file is the documentation
addition only.
