const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const source = b.option([]const u8, "hegel-source", "Build libhegel from this Hegel checkout using Cargo");
    const installed_dir = b.option([]const u8, "hegel-lib-dir", "Directory containing an installed libhegel (disables downloads)");
    const installed_name = b.option([]const u8, "hegel-lib-name", "Installed library name without prefix or extension");
    const system = b.option(bool, "system-libhegel", "Link installed libhegel instead of the pinned release") orelse (installed_dir != null or installed_name != null);
    const header_option = b.option([]const u8, "hegel-header", "Path to a matching hegel.h for a custom engine");
    if (source != null and (system or installed_dir != null or installed_name != null)) fail("hegel-source and installed-library options are mutually exclusive", .{});

    var header: std.Build.LazyPath = b.path("include/hegel.h");
    var library_dir: ?std.Build.LazyPath = null;
    var library_name: []const u8 = "hegel";
    var bundled: ?std.Build.LazyPath = null;

    if (source) |root| {
        if (!target.query.isNative()) fail("hegel-source currently builds for the native target; use an installed target library for cross-compilation", .{});
        const source_root: std.Build.LazyPath = .{ .cwd_relative = b.pathResolve(&.{root}) };
        const cargo = b.addSystemCommand(&.{ "cargo", "build", "--locked", "-p", "hegeltest-c", "--manifest-path" });
        cargo.setCwd(source_root);
        cargo.addFileArg(source_root.path(b, "Cargo.toml"));
        const outputs = cargo.addPrefixedOutputDirectoryArg("--target-dir=", "libhegel");
        // Cargo tracks source changes itself; run it even when its manifest is unchanged.
        cargo.has_side_effects = true;
        library_dir = outputs.path(b, "debug");
        library_name = "hegel_c";
        header = source_root.path(b, "libhegel/include/hegel.h");
    } else if (system) {
        if (installed_dir) |dir| library_dir = .{ .cwd_relative = dir };
        library_name = installed_name orelse "hegel";
    } else {
        if (installed_dir != null or installed_name != null) fail("installed-library options require system-libhegel=true", .{});
        if (header_option != null) fail("hegel-header requires hegel-source or installed-library mode", .{});
        const platform = releasePlatform(target.result);
        const dependency = b.lazyDependency(platform.dependency, .{}) orelse return;
        bundled = dependency.path(platform.asset);
        library_dir = dependency.path("");
        library_name = std.fs.path.stem(platform.asset)["lib".len..];
        b.addNamedLazyPath("libhegel", bundled.?);
        b.getInstallStep().dependOn(&b.addInstallFile(bundled.?, b.fmt("lib/{s}", .{platform.asset})).step);
    }
    if (header_option) |path| header = .{ .cwd_relative = path };

    const translate = b.addTranslateC(.{ .root_source_file = header, .target = target, .optimize = optimize });
    const module = b.addModule("hegel", .{
        .root_source_file = b.path("src/hegel.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = translate.createModule() }},
    });
    if (bundled != null) module.addRPathSpecial("$ORIGIN/../lib");
    if (library_dir) |dir| {
        module.addLibraryPath(dir);
        module.addRPath(dir);
    }
    module.linkSystemLibrary(library_name, .{ .use_pkg_config = .no, .preferred_link_mode = .dynamic });
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/bindings.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "hegel", .module = module }},
    }) });
    b.step("test", "Run bindings tests against libhegel").dependOn(&b.addRunArtifact(tests).step);
    const example = b.addExecutable(.{ .name = "hegel-example", .root_module = b.createModule(.{
        .root_source_file = b.path("examples/properties.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "hegel", .module = module }},
    }) });
    b.installArtifact(example);
    b.step("example", "Run the property testing example").dependOn(&b.addRunArtifact(example).step);
}

fn releasePlatform(target: std.Target) struct { dependency: []const u8, asset: []const u8 } {
    if (target.os.tag != .linux or target.abi != .gnu) fail("prebuilt libhegel requires Linux GNU (glibc); use -Dhegel-source=/checkout or -Dsystem-libhegel=true for other targets", .{});
    if (target.os.version_range.linux.glibc.order(.{ .major = 2, .minor = 34, .patch = 0 }) == .lt) fail("prebuilt libhegel requires glibc >= 2.34; select a compatible target or supply a custom engine", .{});
    return switch (target.cpu.arch) {
        .x86_64 => .{ .dependency = "libhegel_linux_x86_64", .asset = "libhegel-linux-amd64.so" },
        .aarch64 => .{ .dependency = "libhegel_linux_aarch64", .asset = "libhegel-linux-arm64.so" },
        else => fail("no prebuilt libhegel for Linux {s}; supply a custom engine", .{@tagName(target.cpu.arch)}),
    };
}

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.log.err(format, args);
    std.process.exit(1);
}
