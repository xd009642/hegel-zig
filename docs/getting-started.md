# Hegel for Zig

`hegel-zig` provides a Zig 0.16.0 module named `hegel` over libhegel. It runs
properties in process, leaving generation, shrinking, profiles, persistence,
targeting and replay to the engine. The checked-in C header and the default
native libraries are pinned to libhegel 0.53.3. The upstream MIT license for the
header is preserved in `include/LICENSE.hegel`.

## Build and test

Install Zig 0.16.0, then run:

```sh
zig build test
zig build example
zig build
```

Zig fetches the selected platform's hash-pinned archive into its package cache.
No sibling checkout, manual engine build, Cargo, npm or Node installation is
needed. Only the selected target's dependency is fetched; subsequent builds can
run offline once it is cached.

Prebuilt mode currently supports Linux x86_64 and aarch64 with the GNU ABI and
glibc 2.34 or newer. Other operating systems, architectures, musl targets and
older glibc targets require a custom engine. Unsupported targets fail during
build configuration rather than linking an incompatible binary. For example:

```sh
zig build -Dtarget=aarch64-linux-gnu.2.34
```

The archives are Hegel's official per-platform npm releases at version 0.6.3,
which package the shared libraries from the libhegel 0.53.3 GitHub release.
They contain a library and package metadata; Zig consumes the tarball directly.
The manifest pins Zig content hashes, and no npm tooling runs during a build.
These existing upstream archives avoid requiring a separate binary hosting
service for the Zig bindings.

The Linux shared libraries also depend on the platform's `libgcc_s.so.1`.
`zig build` installs the example in `zig-out/bin` and its engine in
`zig-out/lib`. The native x86_64 Debug example finds the shipped library
relative to its executable. The exported module also carries an rpath to the cached library for development
and test executables. Applications distributing their executables should ship
the engine too, as described below.

### Build from a Hegel checkout

For engine development, or a native platform without a prebuilt package, provide
an explicit checkout path:

```sh
zig build test -Dhegel-source=/path/to/hegel
```

This mode requires Cargo. The Zig build runs `cargo build --locked -p
hegeltest-c`, puts its output in the Zig build cache, and translates the header
from that checkout. Cargo runs on each build invocation and handles incremental
source tracking itself. Source mode currently supports native builds only.
The checkout and its Cargo files are not changed.

### Use an installed engine

For a separately installed engine, supply the library directory and matching
header explicitly:

```sh
zig build test -Dhegel-lib-dir=/opt/hegel/lib -Dhegel-lib-name=hegel \
  -Dhegel-header=/opt/hegel/include/hegel.h
```

Providing `hegel-lib-dir` or `hegel-lib-name` selects installed-library mode and
disables release downloads. To use the system linker search paths instead:

```sh
zig build test -Dsystem-libhegel=true
```

The default installed-library name is `hegel`. For a Cargo-built engine use
`-Dhegel-lib-name=hegel_c`. Without `hegel-header`, this mode uses the bundled
0.53.3 header, so the installed engine must match it. Use a library built for
the selected target. Windows users must also make its DLL available to the
loader. Source and installed-library options are mutually exclusive.

## Add to a Zig project

Add a local path dependency to your `build.zig.zon`:

```zig
.dependencies = .{
    .hegel_zig = .{ .path = "../hegel-zig" },
},
```

Import the module in your `build.zig` (here `tests` is your test compile step):

```zig
const hegel_dep = b.dependency("hegel_zig", .{
    .target = target,
    .optimize = optimize,
    // Optional: .@"hegel-lib-dir" = "/opt/hegel/lib",
    // Optional: .@"hegel-lib-name" = "hegel",
});
tests.root_module.addImport("hegel", hegel_dep.module("hegel"));
```

Library linkage and header translation propagate through that module. For an
installed application using prebuilt mode, copy the engine into its install tree:

```zig
const engine = hegel_dep.namedLazyPath("libhegel");
b.getInstallStep().dependOn(&b.addInstallFile(
    engine,
    b.pathJoin(&.{ "lib", std.fs.path.basename(engine.getPath(b)) }),
).step);
```

The module includes `$ORIGIN/../lib` in its runtime search path. Relocation of
the native x86_64 Debug example has been verified. Upstream's Linux libraries
have no ELF SONAME, and the aarch64 cross-build records an absolute cached
library path in `DT_NEEDED`; copying that executable and library alone is not
sufficient to relocate it. Check the final executable's dependency paths before
distributing it. For a deployment that needs stable system paths, use
installed-library mode. `namedLazyPath("libhegel")` is exported only in prebuilt
mode. Custom-engine packaging is the application's responsibility.

## Write a property

```zig
const hegel = @import("hegel");

const Addition = struct {
    pub fn check(_: Addition, tc: *hegel.TestCase) !void {
        const a = try tc.integer(i32, -1000, 1000);
        const b = try tc.integer(i32, -1000, 1000);
        try tc.expect(a + b == b + a, @src());
    }
};

test "addition commutes" {
    try hegel.check(.{ .test_cases = 200, .database_key = "addition" }, Addition{});
}
```

Properties are values with a public `check` method, allowing generators, allocators
and application state to be passed explicitly. Use a pointer receiver when the
property needs mutable state, and reset the system under test for each invocation:
Hegel invokes the same property repeatedly while shrinking and confirming failures.

Use `try` for draws and assumptions. `try tc.assume(condition)` rejects an example.
Returned user errors become shrinkable property failures. `tc.expect(condition,
@src())` groups failures by source location. Ordinary error-returning Zig assertions
also work, but errors without a recorded assertion location are grouped by error
name. Panics, safety traps, `std.debug.assert` and process exits cannot be caught
and shrunk. `StopTest` and `AssumptionFailed` are reserved control errors.

The wrapper keeps engine errors distinct from user failures: invalid generator
bounds abort the run and preserve the context diagnostic. Do not catch generation
control errors and continue drawing. Raw C calls require the caller to respect the
same control flow and handle their errors explicitly.

## Draw values

- `tc.boolean()` and `tc.weightedBoolean(probability)` draw booleans.
- `tc.integer(T, min, max)` uses inclusive bounds for signed and unsigned integer
  types, including `u64`, `i128`, `u128` and non-byte-aligned types.
- `tc.float(options)` draws `f64`, with explicit bounds and NaN/infinity policies.
- `tc.bytes(allocator, size)` draws bytes; free the result with that allocator.
- `tc.text(allocator, generator)` draws UTF-8, including interior NULs; free it
  with that allocator. Text size bounds count Unicode characters, not bytes.
- `tc.sampledFrom(T, values)` selects an element of a nonempty borrowed slice.
- `tc.uuid(version)`, `tc.ipv4()` and `tc.ipv6()` return fixed-size byte arrays.

Construct `StringGenerator.text`, `.regex`, `.email`, `.url` or `.domain` once,
reuse it across cases, then `deinit` it. For variable-sized custom containers,
use `tc.collection(size)` and loop over `try collection.more()`, drawing one
entry each iteration. `collection.reject()` rejects the most recent candidate,
for example a duplicate, so the engine can account for it. Deinitialize the
collection before its test case. Group custom draws with `startSpan`/`stopSpan`.

`tc.note` records text for failure reports. Use it to describe significant drawn
values; draws are not automatically formatted by this frontend. `tc.event` records
statistics and `tc.target` guides exploration toward larger scores.

## Inspect results and replay failures

`hegel.check` is the convenience entry point for `zig test`: it prints the final
failure report and returns `HegelPropertyFailed` or `HegelRunFailed`. For programmatic
access, construct a `Context` and `Settings`, then call `hegel.run(settings,
property, output)` and inspect the returned `Result`:

```zig
var context = try hegel.Context.init();
defer context.deinit();
var settings = try hegel.Settings.init(context, .{ .database = .disabled });
defer settings.deinit();
var result = try hegel.run(settings, property, .stderr());
defer result.deinit();
if (try result.status() == .failed) {
    var failure = try result.failure(0);
    defer failure.deinit();
    if (try failure.reproductionBlob()) |blob| {
        var reproduced = try hegel.replay(settings, blob, property, .stderr());
        defer reproduced.deinit();
    }
}
```

A `Result` owns its data independently of the run. A `Failure` is a separate owned
copy and outlives its result. Strings returned from either borrow the respective
handle; copy them before freeing it. Replay blobs are version-specific and replay
through the engine's bounded confirmation protocol, including nondeterministic
failures. A successful replay run means the failure did not reproduce.

`Run` also exposes the manual `next` / `TestCase.complete` / `result` protocol.
Complete and free each case before requesting the next. Custom output callbacks
use the C calling convention and their state must outlive `Run.deinit`, which can
still emit output.

## Ownership and advanced API

Each `init` or constructor returns an owning handle; call `deinit` exactly once.
Copies of wrapper structs alias the same native handle and must not be freed
independently. Keep the `Context` alive for every wrapper that borrows it and use
one context per thread. Free dependent collections before cases and cases before
runs. Use `defer` to express those lifetimes.

`Options` leaves unspecified values to engine profiles and environment variables.
Use `Settings.set(name, value)` for settings beyond its typed fields. An explicit
`database_key` keeps persisted examples separate between properties. Set
`.database = .disabled` for isolated tests.

The full matching C API is available as `hegel.c`, and wrappers expose `raw`
handles. Temporal generators, grammars, recursive generators, pools and state
machines are currently available through this C surface. `hegel.string`,
`hegel.slice` and `hegel.checkResult` bridge strings and error codes. Follow
`include/hegel.h` for raw handle ownership, callbacks and threading contracts.
