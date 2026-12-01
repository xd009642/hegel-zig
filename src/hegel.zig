const std = @import("std");

/// Complete libhegel C ABI, translated from the matching upstream header.
pub const c = @import("c");

pub const Error = error{ StopTest, AssumptionFailed, Backend, InvalidHandle, InvalidArgument, AlreadyComplete, NotComplete, Internal, ConcurrentUse, Retry, NotFound };

pub fn checkResult(code: c.hegel_result_t) Error!void {
    return switch (code) {
        c.HEGEL_OK => {},
        c.HEGEL_E_STOP_TEST => error.StopTest,
        c.HEGEL_E_ASSUME => error.AssumptionFailed,
        c.HEGEL_E_BACKEND => error.Backend,
        c.HEGEL_E_INVALID_HANDLE => error.InvalidHandle,
        c.HEGEL_E_INVALID_ARG => error.InvalidArgument,
        c.HEGEL_E_ALREADY_COMPLETE => error.AlreadyComplete,
        c.HEGEL_E_NOT_COMPLETE => error.NotComplete,
        c.HEGEL_E_INTERNAL => error.Internal,
        c.HEGEL_E_CONCURRENT_USE => error.ConcurrentUse,
        c.HEGEL_E_RETRY => error.Retry,
        c.HEGEL_E_NOT_FOUND => error.NotFound,
        else => error.Internal,
    };
}

pub fn string(value: []const u8) c.hegel_string_t {
    return .{ .data = value.ptr, .len = value.len };
}

pub fn slice(value: c.hegel_string_t) []const u8 {
    return if (value.len == 0) "" else value.data[0..value.len];
}

fn optionalSlice(value: [*c]const c.hegel_string_t) ?[]const u8 {
    return if (value == null) null else slice(value.*);
}

/// Use a separate context per thread; fallible calls replace diagnostic text.
pub const Context = struct {
    raw: *c.hegel_context_t,

    pub fn init() error{OutOfMemory}!Context {
        return .{ .raw = c.hegel_context_new() orelse return error.OutOfMemory };
    }

    pub fn deinit(self: *Context) void {
        _ = c.hegel_context_free(self.raw);
        self.* = undefined;
    }

    pub fn lastError(self: Context) []const u8 {
        return slice(c.hegel_context_last_error(self.raw));
    }

    pub fn version(self: Context) Error![]const u8 {
        var out: c.hegel_string_t = undefined;
        try checkResult(c.hegel_version(self.raw, &out));
        return slice(out);
    }
};

pub const Verbosity = enum(u32) { normal = c.HEGEL_VERBOSITY_NORMAL, quiet = c.HEGEL_VERBOSITY_QUIET, verbose = c.HEGEL_VERBOSITY_VERBOSE, debug = c.HEGEL_VERBOSITY_DEBUG };
pub const Backend = enum(u32) { default = c.HEGEL_BACKEND_DEFAULT, urandom = c.HEGEL_BACKEND_URANDOM };

/// Null option fields preserve engine profile and environment settings.
pub const Options = struct {
    profile: ?[]const u8 = null,
    test_cases: ?u64 = null,
    seed: ?u64 = null,
    verbosity: ?Verbosity = null,
    backend: ?Backend = null,
    derandomize: ?bool = null,
    database: union(enum) { profile, disabled, path: []const u8 } = .profile,
    database_key: ?[]const u8 = null,
    phases: ?u32 = null,
    suppress_health_checks: ?u32 = null,
    report_multiple_failures: ?bool = null,
};

pub const Settings = struct {
    context: Context,
    raw: *c.hegel_settings_t,

    pub fn init(context: Context, options: Options) Error!Settings {
        var raw: ?*c.hegel_settings_t = null;
        if (options.profile) |profile| {
            try checkResult(c.hegel_settings_new_for_profile(context.raw, string(profile), &raw));
        } else {
            try checkResult(c.hegel_settings_new(context.raw, &raw));
        }
        var self: Settings = .{ .context = context, .raw = raw.? };
        errdefer self.deinit();
        if (options.test_cases) |n| try checkResult(c.hegel_settings_set_test_cases(context.raw, self.raw, n));
        if (options.seed) |seed| try checkResult(c.hegel_settings_set_seed(context.raw, self.raw, seed, true));
        if (options.verbosity) |v| try checkResult(c.hegel_settings_set_verbosity(context.raw, self.raw, @intFromEnum(v)));
        if (options.backend) |v| try checkResult(c.hegel_settings_set_backend(context.raw, self.raw, @intFromEnum(v)));
        if (options.derandomize) |v| try checkResult(c.hegel_settings_set_derandomize(context.raw, self.raw, v));
        switch (options.database) {
            .profile => {},
            .disabled => try checkResult(c.hegel_settings_set_database(context.raw, self.raw, null)),
            .path => |path| {
                const value = string(path);
                try checkResult(c.hegel_settings_set_database(context.raw, self.raw, &value));
            },
        }
        if (options.database_key) |key| {
            const value = string(key);
            try checkResult(c.hegel_settings_set_database_key(context.raw, self.raw, &value));
        }
        if (options.phases) |v| try checkResult(c.hegel_settings_set_phases(context.raw, self.raw, v));
        if (options.suppress_health_checks) |v| try checkResult(c.hegel_settings_set_suppress_health_check(context.raw, self.raw, v));
        if (options.report_multiple_failures) |v| try checkResult(c.hegel_settings_set_report_multiple_failures(context.raw, self.raw, v));
        return self;
    }

    pub fn deinit(self: *Settings) void {
        _ = c.hegel_settings_free(null, self.raw);
        self.* = undefined;
    }

    /// Set any engine setting using its canonical name and textual value.
    pub fn set(self: Settings, key: []const u8, value: []const u8) Error!void {
        try checkResult(c.hegel_settings_set_from_string(self.context.raw, self.raw, string(key), string(value)));
    }
};

pub const Output = struct {
    callback: c.hegel_output_callback_t = null,
    user_data: ?*anyopaque = null,

    pub fn stderr() Output {
        return .{ .callback = c.hegel_output_stderr_callback() };
    }
};

pub const Run = struct {
    context: Context,
    raw: *c.hegel_run_t,

    pub fn init(settings: Settings, output: Output) Error!Run {
        var out: ?*c.hegel_run_t = null;
        try checkResult(c.hegel_run_start(settings.context.raw, settings.raw, output.callback, output.user_data, &out));
        return .{ .context = settings.context, .raw = out.? };
    }

    pub fn replay(settings: Settings, blob: []const u8, output: Output) Error!Run {
        var out: ?*c.hegel_run_t = null;
        try checkResult(c.hegel_run_start_blob(settings.context.raw, settings.raw, string(blob), output.callback, output.user_data, &out));
        return .{ .context = settings.context, .raw = out.? };
    }

    pub fn deinit(self: *Run) void {
        _ = c.hegel_run_free(null, self.raw);
        self.* = undefined;
    }

    /// Complete and deinitialize each returned case before asking for the next.
    pub fn next(self: Run) Error!?TestCase {
        var out: ?*c.hegel_test_case_t = null;
        try checkResult(c.hegel_next_test_case(self.context.raw, self.raw, &out));
        return if (out) |raw| .{ .context = self.context, .raw = raw } else null;
    }

    pub fn result(self: Run) Error!Result {
        var out: ?*c.hegel_run_result_t = null;
        try checkResult(c.hegel_run_result(self.context.raw, self.raw, &out));
        return .{ .context = self.context, .raw = out.? };
    }
};

pub const Size = struct { min: u64 = 0, max: u64 = c.HEGEL_MAX_SIZE_DEFAULT };
pub const FloatOptions = struct {
    min: f64 = -std.math.inf(f64),
    max: f64 = std.math.inf(f64),
    allow_nan: bool = true,
    allow_infinity: bool = true,
    exclude_min: bool = false,
    exclude_max: bool = false,
    smallest_nonzero_magnitude: f64 = 0x1p-1074,
};

pub const Completion = union(enum) {
    valid,
    invalid,
    overrun,
    failure: struct { origin: []const u8, summary: []const u8, detail: []const u8 },
};

pub const TestCase = struct {
    context: Context,
    raw: *c.hegel_test_case_t,
    engine_error: ?Error = null,
    assertion_origin: ?[]const u8 = null,

    pub fn deinit(self: *TestCase) void {
        _ = c.hegel_test_case_free(null, self.raw);
        self.* = undefined;
    }

    fn checked(self: *TestCase, code: c.hegel_result_t) Error!void {
        checkResult(code) catch |err| {
            switch (err) {
                error.StopTest, error.AssumptionFailed => {},
                else => self.engine_error = err,
            }
            return err;
        };
    }

    pub fn assume(_: *TestCase, condition: bool) error{AssumptionFailed}!void {
        if (!condition) return error.AssumptionFailed;
    }

    /// Use when assertion locations should distinguish independently shrunk bugs.
    pub fn expect(self: *TestCase, condition: bool, comptime location: std.builtin.SourceLocation) error{TestExpectedEqual}!void {
        if (!condition) {
            self.assertion_origin = std.fmt.comptimePrint("{s}:{d}:{d}", .{ location.file, location.line, location.column });
            return error.TestExpectedEqual;
        }
    }

    pub fn boolean(self: *TestCase) Error!bool {
        return self.weightedBoolean(0.5);
    }

    pub fn weightedBoolean(self: *TestCase, probability: f64) Error!bool {
        var value: bool = undefined;
        try self.checked(c.hegel_generate_boolean(self.context.raw, self.raw, probability, false, false, &value));
        return value;
    }

    /// Inclusive bounds; signed and unsigned integer types of any width are supported.
    pub fn integer(self: *TestCase, comptime T: type, min: T, max: T) Error!T {
        const info = @typeInfo(T).int;
        if (info.bits <= 63 or (info.bits == 64 and info.signedness == .signed)) {
            var value: i64 = undefined;
            try self.checked(c.hegel_generate_integer(self.context.raw, self.raw, min, max, &value));
            return @intCast(value);
        }
        const byte_count = (info.bits + @intFromBool(info.signedness == .unsigned) + 7) / 8;
        // This lower bound selects exactly byte_count signed bytes on both
        // Zig 0.16 and 0.17, whose integer type construction builtins differ.
        const Signed = std.math.IntFittingRange(-(@as(comptime_int, 1) << (byte_count * 8 - 1)), 0);
        var low: [byte_count]u8 = undefined;
        var high: [byte_count]u8 = undefined;
        var out: [byte_count]u8 = undefined;
        std.mem.writeInt(Signed, &low, min, .little);
        std.mem.writeInt(Signed, &high, max, .little);
        var len: usize = undefined;
        try self.checked(c.hegel_generate_integer_big(self.context.raw, self.raw, &low, low.len, &high, high.len, &out, out.len, &len));
        return @intCast(std.mem.readInt(Signed, &out, .little));
    }

    pub fn float(self: *TestCase, options: FloatOptions) Error!f64 {
        var value: f64 = undefined;
        try self.checked(c.hegel_generate_float(self.context.raw, self.raw, 64, options.min, options.max, options.allow_nan, options.allow_infinity, options.exclude_min, options.exclude_max, options.smallest_nonzero_magnitude, &value));
        return value;
    }

    /// Caller frees the returned allocation with the same Zig allocator.
    pub fn bytes(self: *TestCase, allocator: std.mem.Allocator, size: Size) (Error || std.mem.Allocator.Error)![]u8 {
        var out: c.hegel_generate_bytes_result_t = undefined;
        try self.checked(c.hegel_generate_bytes(self.context.raw, self.raw, size.min, size.max, &out));
        defer _ = c.hegel_generate_bytes_result_free(null, &out);
        return allocator.dupe(u8, out.data[0..out.len]);
    }

    pub fn text(self: *TestCase, allocator: std.mem.Allocator, generator: StringGenerator) (Error || std.mem.Allocator.Error)![]u8 {
        var out: c.hegel_owned_string_t = undefined;
        try self.checked(c.hegel_generate_string(self.context.raw, self.raw, generator.raw, &out));
        defer _ = c.hegel_owned_string_free(null, &out);
        return allocator.dupe(u8, slice(out));
    }

    pub fn sampledFrom(self: *TestCase, comptime T: type, values: []const T) Error!T {
        if (values.len == 0) {
            try checkResult(c.hegel_context_set_error(self.context.raw, string("sampledFrom requires a nonempty population")));
            try self.checked(c.HEGEL_E_INVALID_ARG);
            unreachable;
        }
        return values[try self.integer(usize, 0, values.len - 1)];
    }

    pub fn collection(self: *TestCase, size: Size) Error!Collection {
        var out: ?*c.hegel_collection_t = null;
        try self.checked(c.hegel_new_collection(self.context.raw, self.raw, size.min, size.max, &out));
        return .{ .test_case = self, .raw = out.? };
    }

    pub fn uuid(self: *TestCase, version: ?u8) Error![16]u8 {
        var value: [16]u8 = undefined;
        try self.checked(c.hegel_generate_uuid(self.context.raw, self.raw, version orelse 0, version != null, &value));
        return value;
    }

    pub fn ipv4(self: *TestCase) Error![4]u8 {
        var value: [4]u8 = undefined;
        try self.checked(c.hegel_generate_ipv4(self.context.raw, self.raw, &value));
        return value;
    }

    pub fn ipv6(self: *TestCase) Error![16]u8 {
        var value: [16]u8 = undefined;
        try self.checked(c.hegel_generate_ipv6(self.context.raw, self.raw, &value));
        return value;
    }

    pub fn note(self: *TestCase, value: []const u8) Error!void {
        try self.checked(c.hegel_note(self.context.raw, self.raw, string(value)));
    }

    pub fn event(self: *TestCase, label: []const u8) Error!void {
        try self.checked(c.hegel_event(self.context.raw, self.raw, string(label)));
    }

    pub fn target(self: *TestCase, value: f64, label: []const u8) Error!void {
        try self.checked(c.hegel_target(self.context.raw, self.raw, value, string(label)));
    }

    pub fn startSpan(self: *TestCase, label: u64) Error!void {
        try self.checked(c.hegel_start_span(self.context.raw, self.raw, label));
    }

    pub fn stopSpan(self: *TestCase, discard: bool) Error!void {
        try self.checked(c.hegel_stop_span(self.context.raw, self.raw, discard));
    }

    pub fn complete(self: *TestCase, completion: Completion) Error!void {
        const code = switch (completion) {
            .valid => c.hegel_mark_complete(self.context.raw, self.raw, c.HEGEL_STATUS_VALID, null, null, null),
            .invalid => c.hegel_mark_complete(self.context.raw, self.raw, c.HEGEL_STATUS_INVALID, null, null, null),
            .overrun => c.hegel_mark_complete(self.context.raw, self.raw, c.HEGEL_STATUS_OVERRUN, null, null, null),
            .failure => |f| blk: {
                const origin = string(f.origin);
                const summary = string(f.summary);
                const detail = string(f.detail);
                break :blk c.hegel_mark_complete(self.context.raw, self.raw, c.HEGEL_STATUS_INTERESTING, &origin, &summary, &detail);
            },
        };
        try checkResult(code);
    }
};

pub const Collection = struct {
    test_case: *TestCase,
    raw: *c.hegel_collection_t,

    pub fn deinit(self: *Collection) void {
        _ = c.hegel_collection_free(null, self.raw);
        self.* = undefined;
    }

    pub fn more(self: Collection) Error!bool {
        var out: bool = undefined;
        try self.test_case.checked(c.hegel_collection_more(self.test_case.context.raw, self.test_case.raw, self.raw, &out));
        return out;
    }

    pub fn reject(self: Collection) Error!void {
        try self.test_case.checked(c.hegel_collection_reject(self.test_case.context.raw, self.test_case.raw, self.raw, null));
    }
};

pub const TextOptions = struct {
    size: Size = .{},
    codec: ?[]const u8 = null,
    min_codepoint: u32 = 0,
    max_codepoint: u32 = std.math.maxInt(u32),
    include_characters: []const u8 = "",
    exclude_characters: []const u8 = "",
};

/// Owns an immutable generator; build once and reuse across test cases.
pub const StringGenerator = struct {
    raw: *c.hegel_string_generator_t,

    pub fn text(context: Context, options: TextOptions) Error!StringGenerator {
        var out: ?*c.hegel_string_generator_t = null;
        const codec = if (options.codec) |v| string(v) else null;
        try checkResult(c.hegel_string_generator_text(context.raw, options.size.min, options.size.max, if (codec) |*v| v else null, options.min_codepoint, options.max_codepoint, null, 0, null, 0, string(options.include_characters), string(options.exclude_characters), &out));
        return .{ .raw = out.? };
    }

    pub fn regex(context: Context, pattern: []const u8, fullmatch: bool, alphabet: ?StringGenerator) Error!StringGenerator {
        var out: ?*c.hegel_string_generator_t = null;
        try checkResult(c.hegel_string_generator_regex(context.raw, string(pattern), fullmatch, if (alphabet) |a| a.raw else null, &out));
        return .{ .raw = out.? };
    }

    pub fn email(context: Context) Error!StringGenerator {
        var out: ?*c.hegel_string_generator_t = null;
        try checkResult(c.hegel_string_generator_email(context.raw, &out));
        return .{ .raw = out.? };
    }

    pub fn url(context: Context) Error!StringGenerator {
        var out: ?*c.hegel_string_generator_t = null;
        try checkResult(c.hegel_string_generator_url(context.raw, &out));
        return .{ .raw = out.? };
    }

    pub fn domain(context: Context, max_length: u64) Error!StringGenerator {
        var out: ?*c.hegel_string_generator_t = null;
        try checkResult(c.hegel_string_generator_domain(context.raw, max_length, &out));
        return .{ .raw = out.? };
    }

    pub fn deinit(self: *StringGenerator) void {
        _ = c.hegel_string_generator_free(null, self.raw);
        self.* = undefined;
    }
};

pub const Status = enum(c_uint) { passed = c.HEGEL_RUN_STATUS_PASSED, failed = c.HEGEL_RUN_STATUS_FAILED, engine_error = c.HEGEL_RUN_STATUS_ERROR };
pub const RunErrorKind = enum(c_uint) { none = c.HEGEL_RUN_ERROR_NONE, health_check = c.HEGEL_RUN_ERROR_HEALTH_CHECK, flaky = c.HEGEL_RUN_ERROR_FLAKY, nondeterministic = c.HEGEL_RUN_ERROR_NONDETERMINISTIC, unsatisfiable = c.HEGEL_RUN_ERROR_UNSATISFIABLE, usage = c.HEGEL_RUN_ERROR_USAGE, internal = c.HEGEL_RUN_ERROR_INTERNAL };

/// Owns a result independently of its run. Returned strings borrow this handle.
pub const Result = struct {
    context: Context,
    raw: *c.hegel_run_result_t,

    pub fn deinit(self: *Result) void {
        _ = c.hegel_run_result_free(null, self.raw);
        self.* = undefined;
    }

    pub fn status(self: Result) Error!Status {
        var out: c.hegel_run_status_t = undefined;
        try checkResult(c.hegel_run_result_status(self.context.raw, self.raw, &out));
        return @enumFromInt(out);
    }

    pub fn errorMessage(self: Result) Error!?[]const u8 {
        var out: [*c]const c.hegel_string_t = null;
        try checkResult(c.hegel_run_result_error(self.context.raw, self.raw, &out));
        return optionalSlice(out);
    }

    pub fn errorKind(self: Result) Error!RunErrorKind {
        var out: c.hegel_run_error_kind_t = undefined;
        try checkResult(c.hegel_run_result_error_kind(self.context.raw, self.raw, &out, null));
        return @enumFromInt(out);
    }

    pub fn failureCount(self: Result) Error!usize {
        var out: usize = undefined;
        try checkResult(c.hegel_run_result_failure_count(self.context.raw, self.raw, &out));
        return out;
    }

    pub fn failure(self: Result, index: usize) Error!Failure {
        var out: ?*c.hegel_failure_t = null;
        try checkResult(c.hegel_run_result_failure(self.context.raw, self.raw, index, &out));
        return .{ .context = self.context, .raw = out.? };
    }
};

pub const Failure = struct {
    context: Context,
    raw: *c.hegel_failure_t,

    pub fn deinit(self: *Failure) void {
        _ = c.hegel_failure_free(null, self.raw);
        self.* = undefined;
    }

    pub fn origin(self: Failure) Error![]const u8 {
        var out: c.hegel_string_t = undefined;
        try checkResult(c.hegel_failure_origin(self.context.raw, self.raw, &out));
        return slice(out);
    }

    pub fn reproductionBlob(self: Failure) Error!?[]const u8 {
        var out: [*c]const c.hegel_string_t = null;
        try checkResult(c.hegel_failure_reproduction_blob(self.context.raw, self.raw, &out));
        return optionalSlice(out);
    }

    pub fn caveat(self: Failure) Error!?[]const u8 {
        var out: [*c]const c.hegel_string_t = null;
        try checkResult(c.hegel_failure_caveat(self.context.raw, self.raw, &out));
        return optionalSlice(out);
    }

    pub fn output(self: Failure) Error!?[]const u8 {
        var out: [*c]const c.hegel_string_t = null;
        try checkResult(c.hegel_failure_output(self.context.raw, self.raw, &out));
        return optionalSlice(out);
    }

    pub fn diagnostic(self: Failure) Error!?[]const u8 {
        var out: [*c]const c.hegel_string_t = null;
        try checkResult(c.hegel_failure_diagnostic(self.context.raw, self.raw, &out));
        return optionalSlice(out);
    }
};

/// Property exposes `pub fn check(self: @TypeOf(property), tc: *TestCase) !void`.
/// Returned user errors are shrinkable failures. Propagate generation controls
/// with `try`; engine usage errors abort the run and preserve their diagnostic.
pub fn run(settings: Settings, property: anytype, output: Output) anyerror!Result {
    var execution = try Run.init(settings, output);
    defer execution.deinit();
    return drive(execution, property);
}

pub fn replay(settings: Settings, blob: []const u8, property: anytype, output: Output) anyerror!Result {
    var execution = try Run.replay(settings, blob, output);
    defer execution.deinit();
    return drive(execution, property);
}

fn drive(execution: Run, property: anytype) anyerror!Result {
    while (try execution.next()) |value| {
        var tc = value;
        defer tc.deinit();
        var completion: Completion = .valid;
        property.check(&tc) catch |err| {
            if (tc.engine_error) |engine_error| return engine_error;
            completion = switch (err) {
                error.StopTest => .overrun,
                error.AssumptionFailed => .invalid,
                else => .{ .failure = .{
                    .origin = tc.assertion_origin orelse @errorName(err),
                    .summary = @errorName(err),
                    .detail = @errorName(err),
                } },
            };
        };
        if (tc.engine_error) |err| return err;
        try tc.complete(completion);
    }
    return execution.result();
}

/// Integrates with `zig test`: prints final failure diagnostics and returns an error.
/// Panics cannot be captured; use error-returning assertions such as tc.expect.
pub fn check(options: Options, property: anytype) anyerror!void {
    var context = try Context.init();
    defer context.deinit();
    var settings = Settings.init(context, options) catch |err| {
        std.debug.print("Hegel: {s}\n", .{context.lastError()});
        return err;
    };
    defer settings.deinit();
    var result = run(settings, property, .stderr()) catch |err| {
        std.debug.print("Hegel: {s}\n", .{context.lastError()});
        return err;
    };
    defer result.deinit();
    switch (try result.status()) {
        .passed => {},
        .engine_error => {
            std.debug.print("Hegel: {s}\n", .{(try result.errorMessage()) orelse "run failed"});
            return error.HegelRunFailed;
        },
        .failed => {
            for (0..try result.failureCount()) |i| {
                var failure = try result.failure(i);
                defer failure.deinit();
                std.debug.print("Hegel failure: {s}\n", .{try failure.origin()});
                if (try failure.output()) |v| std.debug.print("{s}\n", .{v});
                if (try failure.diagnostic()) |v| std.debug.print("{s}\n", .{v});
                if (try failure.caveat()) |v| std.debug.print("{s}\n", .{v});
                if (try failure.reproductionBlob()) |v| std.debug.print("Reproduction blob: {s}\n", .{v});
            }
            return error.HegelPropertyFailed;
        },
    }
}
