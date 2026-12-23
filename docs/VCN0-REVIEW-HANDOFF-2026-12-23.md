# VCN0 Review and Continuation Handoff — 2026-12-23

## Purpose

This document records the current static review of the VCN0 bring-up and submission path in Vermilion-XTX, the verified development environment, and the next steps. It is a handoff for continuing the investigation later.

## Repository and working environment

- Repository: `kyroshixcorp-sudo/Vermilion-XTX`
- Local working directory: `~/src/Vermilion-XTX`
- Host: `kyroshix-pc`
- OS: Cutefish OS, Debian 13 base
- Kernel: `6.12.122+deb13-amd64`
- Architecture: `x86_64`
- Related SDK directory: `~/src/MacKernelSDK`
- Darling is installed and usable for the macOS build/toolchain environment.

### Darling toolchain previously observed

The following versions/tools were reported in the Darling environment. Recheck them before relying on them because the environment may have changed:

- Darwin: `25.4.0`, x86_64
- Apple Clang: `21.0.0` (`clang-2100.1.1.101`)
- Apple linker: `ld-1267`
- LLVM/TAPI: `21.0.0`
- macOS SDK: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk`, version `26.5`
- macOS Tahoe build examined: `25G241`
- Tools observed in Darling: `clang`, `clang++`, `ld`, `codesign`, `xcrun`, `otool`, `nm`, `lipo`
- `llvm-nm` and `llvm-objdump` were not available in that environment.
- The Linux host's `/usr/bin/nm` cannot inspect Mach-O binaries; use the Darling toolchain for Mach-O inspection.

Build dependencies encountered in project work include MacKernelSDK, Vulkan-Headers, Mesa (previously referenced commit `f5cb8ee0`), Meson, Ninja, glslangValidator, Python 3 modules (mako, pyyaml, markupsafe, packaging), FFmpeg n7.1 plus project patches, and Cargo/Rust for translator work. Their current installation state and exact versions have NOT been verified in this handoff.

## Hardware scope

- GPU: ASRock Radeon RX 7900 XTX 24 GB OC (Navi 31 / RDNA 3).
- No hardware VCN/GPU tests were run as part of this review.
- Do not run hardware tests until static review and offline validation are complete and the user explicitly authorizes hardware testing.

## Git state and remote caveat

The remote `main` HEAD previously observed was:

`a9f94f959c0bc3d7e78a64ee220b8c63aa962f2f`

The local source inspected during this review contained VCN changes that were not present in that remote snapshot. Therefore, do not assume the local working tree is fully represented on GitHub. Before continuing:

1. Run `git status --short --branch`.
2. Record `git rev-parse HEAD` and `git log -5 --oneline --decorate`.
3. Fetch and compare local HEAD with `origin/main`.
4. Review the diff before staging or committing anything.
5. Do not overwrite or reset local work to match the remote without explicit approval.

The project HEAD previously noted locally was `a9f94f9` (`a9f94f959c0bc3d7e78a64ee220b8c63aa962f2f`); verify the current local and remote values rather than assuming they remain unchanged.

## VCN0 code reviewed

Files inspected:

- `src/vermilion-boot/phx_vcn_mmhub.cpp`
- `src/vermilion-boot/phx_core.cpp`
- `src/vermilion-boot/phx_sysctl.cpp`
- `src/vermilion-boot/phx_classes.cpp`

### Current implementation observations

- `PhxBringup::vcnCtl(int v)` validates MMIO, framebuffer aperture, MC base, fence bounds, and `gpuLock`.
- VCN control currently allocates `gVcnLock` lazily with a check-then-allocate sequence.
- The observed lock order in `vcnCtl` is `gVcnLock -> gpuLock`.
- Mode 0 attempts to retire completed work and only disables the queue when the queue is empty, the ring is idle, and `gMmvmOn` is false; otherwise it returns `EBUSY`.
- Mode 1 adopts VCN0 when the queue is not ready, checks power/ring state and alignment, initializes queue metadata, then publishes readiness and updates VCN state.
- Mode 2 submits an END+NOP ring test and waits for RPTR progress. On timeout it retains queue ownership metadata, disables the VCN-on state, and returns `ETIMEDOUT`.
- `gpuSubmitVcn()` checks readiness and VM context before taking `gpuLock`, then revalidates under the lock. It rechecks after waiting for space and writes IB/FENCE/TRAP/END before updating WPTR.
- `mmvmCtl()` also uses `gpuLock`.
- `vcnStat()` reads VCN state, queue readiness, counters, MMIO and fence information without taking `gpuLock`.
- `phx_sysctl.cpp` defines VCN state/counters and the sysctl handlers for `debug.phxvcn` and `debug.phxvcn_stat`.
- `phx_core.cpp` publishes `gPhx = this` early in `start()`, before all initialization is complete.
- In the inspected `stop()` path, `gVcnLock` is freed and VCN state is reset before the VCN sysctl OIDs are unregistered; `gPhx` is then cleared and GPU resources/lock are released.
- The registration site for the VCN sysctl OIDs had not yet been located. A prior search showed unregister calls but did not establish where registration occurs.

These are observations from the inspected source, not proof that every suspected race is exploitable. Confirm against the current working tree and the target kernel/API contracts.

## Risks and questions still open

1. **Lazy lock initialization:** determine whether concurrent callers can reach the check-then-allocate sequence for `gVcnLock`. Design one-time initialization without changing the established lock hierarchy.
2. **Statistics snapshot:** `vcnStat()` may observe a mixed snapshot because it reads state and queue/MMIO/fence data without synchronization. Design a safe snapshot; do not hold internal locks across sysctl copyout.
3. **Sysctl teardown semantics:** verify the exact target-kernel behavior of `sysctl_unregister_oid()` and `CTLFLAG_LOCKED`, especially whether unregister waits for in-flight handlers. Do not assume it drains handlers.
4. **Service publication:** determine whether handlers can observe `gPhx` during partial `start()` initialization. Establish safe publication and teardown/drain ordering if needed.
5. **Complete access audit:** find every reader and writer of `gVcnOn`, `gq[2]`, `gVcnWptr`, `gVcnTestsOk`, `gVcnTestsFail`, `gVcnLastUs`, and `gVcnLastErr`, including watchdog, retirement, sysctl and teardown paths.
6. **Lock order:** preserve the observed `gVcnLock -> gpuLock` order. Ensure diagnostics or new paths never acquire these in reverse order. Check all other locks involved in VCN/MMVM lifecycle.
7. **Registration lifecycle:** locate all `sysctl_register_oid` calls and map registration, handler entry, unregister, and resource destruction.

## Recommended continuation sequence

1. Reconfirm repository identity, current branch, working-tree status, local HEAD and remote HEAD. Preserve uncommitted local work.
2. Locate VCN sysctl registration and inspect the full `start()` and `stop()` lifecycle:
   ```sh
   cd "$HOME/src/Vermilion-XTX" || exit 1
   grep -RIn -B3 -A5 'sysctl_register_oid' src/vermilion-boot
   sed -n '1,180p' src/vermilion-boot/phx_core.cpp
   ```
3. Audit all VCN state/queue references:
   ```sh
   grep -RInE 'gVcnOn|gVcnWptr|gVcnTestsOk|gVcnTestsFail|gVcnLastUs|gVcnLastErr|gVcnLock|gq\[2\]' src/vermilion-boot
   ```
4. Check target kernel headers/source for sysctl unregister and locking semantics. Record exact source/version evidence.
5. Write down the lifecycle and lock-order model before changing code.
6. Propose minimal fixes for confirmed races only. Explain the affected invariants and obtain user approval before modifying files.
7. Add focused offline/mock tests for initialization, queue ownership, submit/disable interactions, and teardown.
8. Build the smallest affected targets first; record exact commands, tool versions, exit status, and relevant diagnostics.
9. Run offline tests. Do not treat compilation alone as runtime validation.
10. Only after static review and offline tests pass, request explicit authorization for controlled RX 7900 XTX hardware validation.

## Work completed in this review

- Inspected the VCN0 control, submission, sysctl, and service lifecycle code listed above.
- Identified synchronization and lifecycle questions requiring confirmation.
- Recorded the development OS/kernel and previously observed Darling toolchain environment.

## Work NOT completed

- No source files were modified.
- No bug fix was applied.
- No build was run.
- No unit/offline test was run.
- No GPU/VCN hardware test was run.
- No local changes were staged or committed as part of this review.
- The sysctl registration location and target-kernel unregister semantics remain unverified.

## Safety and continuation constraints

- Do not change files, stage, commit, reset, or push local work without the user's explicit authorization.
- Explain proposed changes before applying them.
- Do not run VCN/GPU hardware tests without explicit authorization.
- Keep diagnostic output focused; avoid large unrestricted dumps.
- Recheck all environment versions and Git refs at the beginning of the next session.
