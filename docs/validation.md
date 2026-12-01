# Validation

Validated with Zig 0.16.0 and libhegel 0.53.3 on Linux x86_64.

- Default prebuilt mode: seven tests pass in Debug and ReleaseSafe.
- Installed-library mode: seven tests pass against the adjacent development
  build, selected through explicit `hegel-lib-dir` and `hegel-lib-name` options.
- Source mode: seven tests pass after Cargo builds the supplied checkout into
  the Zig cache. The Hegel checkout remains unchanged.
- `zig build example`: the reverse-twice property passes 200 cases.
- `zig build`: installs the example and its shared engine.
- The native x86_64 Debug install tree was copied to another location and run
  from `/tmp`. The loader selected the copied engine through `$ORIGIN/../lib`.
- The example cross-compiles for `aarch64-linux-gnu.2.34`; its target architecture
  and engine dependency were inspected. It was not executed on aarch64.
- Unsupported musl, old-glibc and x86-32 targets fail during configuration with
  actionable diagnostics. Conflicting source/system options also fail.
- A separate consumer imports the module and installs its exported native
  library. A second build consumes a fetched package containing only the files
  listed in `build.zig.zon`, with no adjacent Hegel checkout.
- `zig fmt --check build.zig build.zig.zon src tests examples` passes.
- The bundled header matches the upstream checkout byte for byte.

The official npm archives were downloaded for validation using npm. Their Linux
library SHA-256 digests match the GitHub libhegel 0.53.3 release asset digests.
Zig computed the manifest's package hashes from the actual downloaded archives.
Builds were validated with those archives populated in Zig's package cache;
fresh HTTP fetching by Zig itself was not validated in this restricted session.
Consumers do not need npm. Lazy dependencies leave installed/source modes free
of release-package downloads.

The C header defines the binding contracts: inclusive integer bounds, signed
little-endian buffers for large integers, length-delimited strings, independent
result/failure ownership, completion statuses, and replay behavior. Tests use
those contracts as their expectations rather than recording current output.
The shrink test supplies a monotonic predicate with its known boundary at 10.
It also verifies that a fixed property may pass on replay and that a changed draw
shape stops replay without becoming a property failure. Integer tests run both
100 and 1,000 cases to exercise a supported configuration change.

To verify regression detection, the runner was temporarily changed to complete
property failures as valid examples. The shrink/replay test failed with
`expected .failed, found .passed`. The change was reverted, and the complete
suite passed again. This establishes detection of swallowed failures; it does
not establish detection of every possible binding defect.

The tests use the real engine. Zig's testing allocator checks Zig-owned results;
allocation-failure tests exercise cleanup of foreign buffers but do not measure
Rust-side allocation balance. Runtime execution on aarch64, other operating
systems and other Zig versions has not been validated. The upstream Linux
libraries lack ELF SONAMEs; the aarch64 cross-build records an absolute cached
engine path in `DT_NEEDED`, so that executable is not relocatable without
additional deployment handling. Advanced APIs exposed only through `hegel.c`
use the upstream engine's tests and have no additional Zig behavioral coverage
yet.
