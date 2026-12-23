<p align="center">
  <img src="assets/brand/vermilion-xtx.svg" alt="Vermilion-XTX logo" width="200">
</p>

<h1 align="center">Vermilion-XTX</h1>

<p align="center">Experimental macOS graphics acceleration for the AMD Radeon RX 7900 XTX.</p>

Vermilion-XTX is an independent, noncommercial fork of [Vermilion](https://github.com/leolivm/vermilion) by leolivm. The project focuses on bringing the RX 7900 XTX to macOS, improving driver stability and addressing issues inherited from upstream.

## Compatibility

| GPU | Status |
|---|---|
| Radeon RX 7900 XTX (24 GB) | Exclusive development and testing target |
| Radeon RX 7900 XT (20 GB) | May still function, but not actively supported |
| Other GPUs | Not supported |

Target operating system: macOS Tahoe 26.7.1 (x86_64).

## Current progress

- RX 7900 XTX-specific GPU configuration and support for its 24 GB VRAM layout.
- Security hardening and fixes for kernel memory-management issues.
- Improved GPU initialization failure handling and boot recovery.
- Driver changes reviewed against Linux `amdgpu` and Mesa RADV.
- Safer GPU queue arithmetic: overflow-aware range, capacity and monotonic WPTR checks.
- Additional validation of queue adoption inputs, submission pointers/counts and ring-buffer bounds.
- VCN0 state transitions and queue retirement are serialized under `gpuLock`; VCN submissions recheck activation while holding the lock.
- VCN ring-test space is only retired after RPTR confirms completion; a timed-out test keeps its queue ownership span reserved.
- Sysctl formatting and output-length calculations use bounded `size_t` arithmetic.

These changes are under development and are not a validated end-user release. The goal is reliable hardware acceleration and Metal support, not just GPU detection.

## Offline tests and checks

The repository includes host-side tests that exercise pure helper logic without IOKit or GPU access:

| Test | Coverage |
|---|---|
| `tests/mock/queue_bounds_test.cpp` | Range validation, 32-bit address limits, WPTR overflow, queue occupancy and capacity |
| `tests/mock/vcnctl_state_test.cpp` | VCN submission gating, completion-only ring-test retirement and monotonic fence-history retirement |
| `tests/mock/vcnstuck_test.sh` | VCN stuck-queue ownership/lifetime rules and mutation checks |

The new host suites are registered in `tools/dev/linux-check/check.sh`. Run the host C++ suite set with:

```bash
bash tools/dev/linux-check/check.sh "$PWD" -h
```

Run the focused tests individually with the project's host-suite wrapper:

```bash
SUITE=queue_bounds_test.sh bash tools/dev/linux-check/hostsuite.sh "$PWD"
SUITE=vcnctl_state_test.sh bash tools/dev/linux-check/hostsuite.sh "$PWD"
SUITE=vcnstuck_test.sh bash tools/dev/linux-check/hostsuite.sh "$PWD"
```

The focused C++ test sources were also compiled and executed without sanitizers during review: `queue_bounds_test` reported 25 passed / 0 failed, and `vcnctl_state_test` reported 10 passed / 0 failed. Sanitizer-enabled runs and the full kernel-target build must be verified separately in the target development environment.

These host tests validate helper logic and source-level invariants only. They do not initialize VCN, access GPU registers, prove kernel concurrency behavior, or validate the driver on physical hardware.

## Known limitations and next work

- `gVcnLock` is still initialized lazily with a check-then-allocate sequence; concurrent initialization must be audited and corrected if reachable.
- The VCN sysctl statistics path still needs a consistent snapshot strategy.
- The exact target-kernel semantics of `sysctl_unregister_oid()` and in-flight handler draining still need verification.
- The `start()` / `stop()` publication and teardown ordering for `gPhx`, VCN sysctls, locks and GPU resources remains to be fully audited.
- A complete reader/writer audit of VCN state and queue metadata is still required.
- Sanitizer-enabled host runs, full target compilation and physical RX 7900 XTX validation remain outstanding.

No physical GPU/VCN test is claimed by the offline test results. Hardware testing must be performed only after the static review and offline checks are complete and explicitly authorized.

## Availability

Vermilion-XTX is under active development. There is no validated end-user build or installation procedure yet.

## Credits

Full credit to **[leolivm](https://github.com/leolivm/vermilion)** and the original Vermilion contributors for the driver that made this fork possible. Thanks also to NullMoth, nullarc, Mesa, AMD's Linux driver developers and all other contributors listed in [CREDITS.md](CREDITS.md).

## Licensing

Source-available for noncommercial use. The original component licenses and copyright notices remain intact, including the PolyForm Noncommercial restrictions on the accelerator and Metal plugin. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
