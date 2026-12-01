const std = @import("std");
const h = @import("hegel");
const t = std.testing;

const options: h.Options = .{ .profile = "base", .test_cases = 100, .seed = 42, .database = .disabled };

// ABI contract: integers use inclusive bounds, including unsigned values above i64.
// A sign-extension or endianness regression must fail; changing the run size is valid.
test "integer bounds across signed unsigned and non-byte-aligned types" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    const Property = struct {
        calls: usize = 0,
        pub fn check(self: *@This(), tc: *h.TestCase) !void {
            self.calls += 1;
            inline for (.{ i7, i64, i65, i128, u1, u64, u65, u128 }) |T| {
                const min = std.math.minInt(T);
                const max = std.math.maxInt(T);
                const value = try tc.integer(T, min, max);
                try t.expect(value >= min and value <= max);
                try t.expectEqual(min, try tc.integer(T, min, min));
                try t.expectEqual(max, try tc.integer(T, max, max));
            }
        }
    };
    var property: Property = .{};
    var result = try h.run(settings, &property, .{});
    defer result.deinit();
    try t.expectEqual(h.Status.passed, try result.status());
    try t.expect(property.calls >= 100);
    try settings.set("test_cases", "1000");
    property.calls = 0;
    var extended = try h.run(settings, &property, .{});
    defer extended.deinit();
    try t.expectEqual(h.Status.passed, try extended.status());
    try t.expect(property.calls >= 1000);
}

const Threshold = struct {
    minimum_failure: u64 = std.math.maxInt(u64),
    pub fn check(self: *@This(), tc: *h.TestCase) !void {
        const n = try tc.integer(u64, 0, 1000);
        if (n >= 10) {
            self.minimum_failure = @min(self.minimum_failure, n);
            try tc.note("threshold counterexample");
            try tc.expect(false, @src());
        }
    }
};

// A runner that swallows errors or omits completion cannot shrink and replay this
// known monotonic failure. The threshold is our oracle, independent of engine output.
test "shrinking failure ownership and reproduction" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    var property: Threshold = .{};
    var result = try h.run(settings, &property, .{});
    try t.expectEqual(h.Status.failed, try result.status());
    try t.expectEqual(@as(usize, 1), try result.failureCount());
    try t.expectEqual(@as(u64, 10), property.minimum_failure);
    var failure = try result.failure(0);
    defer failure.deinit();
    result.deinit();
    try t.expect(std.mem.indexOf(u8, try failure.origin(), "bindings.zig:") != null);
    try t.expectEqualStrings("TestExpectedEqual", (try failure.diagnostic()).?);
    try t.expect(std.mem.indexOf(u8, (try failure.output()).?, "threshold counterexample") != null);
    try t.expectEqual(@as(?[]const u8, null), try failure.caveat());
    const blob = (try failure.reproductionBlob()).?;
    var replay_property: Threshold = .{};
    var reproduced = try h.replay(settings, blob, &replay_property, .{});
    defer reproduced.deinit();
    try t.expectEqual(h.Status.failed, try reproduced.status());
    try t.expectEqual(@as(u64, 10), replay_property.minimum_failure);
    const Fixed = struct {
        pub fn check(_: @This(), tc: *h.TestCase) !void {
            _ = try tc.integer(u64, 0, 1000);
        }
    };
    var fixed = try h.replay(settings, blob, Fixed{}, .{});
    defer fixed.deinit();
    try t.expectEqual(h.Status.passed, try fixed.status());
    const ChangedShape = struct {
        after_draw: usize = 0,
        pub fn check(self: *@This(), tc: *h.TestCase) !void {
            _ = try tc.boolean();
            self.after_draw += 1;
        }
    };
    var changed_shape: ChangedShape = .{};
    var mismatch = try h.replay(settings, blob, &changed_shape, .{});
    defer mismatch.deinit();
    try t.expectEqual(h.Status.passed, try mismatch.status());
    try t.expectEqual(@as(usize, 0), changed_shape.after_draw);
}

// Invalid draw bounds are a usage error, never a shrinkable user assertion.
// Cleanup must preserve libhegel's diagnostic for the caller.
test "generator errors abort without losing diagnostics" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    const Property = struct {
        pub fn check(_: @This(), tc: *h.TestCase) !void {
            _ = try tc.integer(i64, 10, 0);
        }
    };
    try t.expectError(error.InvalidArgument, h.run(settings, Property{}, .{}));
    try t.expect(context.lastError().len > 0);
}

// Impossible assumptions must produce an engine verdict rather than a pass or a
// property failure; admitting valid examples must remain supported.
test "assumptions and engine error reporting" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    const RejectAll = struct {
        pub fn check(_: @This(), tc: *h.TestCase) !void {
            _ = try tc.boolean();
            try tc.assume(false);
        }
    };
    var result = try h.run(settings, RejectAll{}, .{});
    defer result.deinit();
    try t.expectEqual(h.Status.engine_error, try result.status());
    try t.expect((try result.errorKind()) != .none);
    try t.expect((try result.errorMessage()).?.len > 0);
    const SomeValid = struct {
        pub fn check(_: @This(), tc: *h.TestCase) !void {
            try tc.assume(try tc.boolean());
        }
    };
    var valid = try h.run(settings, SomeValid{}, .{});
    defer valid.deinit();
    try t.expectEqual(h.Status.passed, try valid.status());
}

// C strings are length-delimited: an embedded NUL must survive the ownership
// transfer to a Zig allocator. Changes to the number of cases remain valid.
test "owned strings and bytes preserve data and release allocations" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    var generator = try h.StringGenerator.text(context, .{ .size = .{ .min = 3, .max = 3 }, .min_codepoint = 0, .max_codepoint = 0 });
    defer generator.deinit();
    const Property = struct {
        generator: h.StringGenerator,
        pub fn check(self: @This(), tc: *h.TestCase) !void {
            const text = try tc.text(t.allocator, self.generator);
            defer t.allocator.free(text);
            try t.expectEqualSlices(u8, &.{ 0, 0, 0 }, text);
            const bytes = try tc.bytes(t.allocator, .{ .min = 0, .max = 32 });
            defer t.allocator.free(bytes);
            try t.expect(bytes.len <= 32);
        }
    };
    var result = try h.run(settings, Property{ .generator = generator }, .{});
    defer result.deinit();
    try t.expectEqual(h.Status.passed, try result.status());
}

// libhegel collections determine their length adaptively. more() must terminate
// at the requested fixed length, while the client draws one value per iteration.
test "collections floats network values and generator reuse" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    var regex = try h.StringGenerator.regex(context, "[a-z]{2,4}", true, null);
    defer regex.deinit();
    var email = try h.StringGenerator.email(context);
    defer email.deinit();
    var url = try h.StringGenerator.url(context);
    defer url.deinit();
    var domain = try h.StringGenerator.domain(context, 63);
    defer domain.deinit();
    const Property = struct {
        generators: []const h.StringGenerator,
        pub fn check(self: @This(), tc: *h.TestCase) !void {
            var collection = try tc.collection(.{ .min = 3, .max = 3 });
            defer collection.deinit();
            var count: usize = 0;
            while (try collection.more()) {
                _ = try tc.sampledFrom(u8, &.{ 1, 2, 3 });
                count += 1;
            }
            try t.expectEqual(@as(usize, 3), count);
            const number = try tc.float(.{ .min = -10, .max = 10, .allow_nan = false, .allow_infinity = false });
            try t.expect(number >= -10 and number <= 10);
            const uuid = try tc.uuid(4);
            try t.expectEqual(@as(u8, 4), uuid[6] >> 4);
            _ = try tc.ipv4();
            _ = try tc.ipv6();
            try tc.event("generated");
            try tc.target(number, "number");
            try tc.startSpan(42);
            _ = try tc.weightedBoolean(0.25);
            try tc.stopSpan(false);
            for (self.generators) |generator| {
                const value = try tc.text(t.allocator, generator);
                defer t.allocator.free(value);
                try t.expect(value.len > 0);
            }
        }
    };
    var result = try h.run(settings, Property{ .generators = &.{ regex, email, url, domain } }, .{});
    defer result.deinit();
    try t.expectEqual(h.Status.passed, try result.status());
}

// An exhausted allocator must unwind foreign buffers through their own destructor;
// a successful allocator must still return independently owned Zig memory.
test "allocation failures propagate and allow subsequent draws" {
    var context = try h.Context.init();
    defer context.deinit();
    var settings = try h.Settings.init(context, options);
    defer settings.deinit();
    var generator = try h.StringGenerator.text(context, .{ .size = .{ .min = 3, .max = 3 }, .codec = "ascii" });
    defer generator.deinit();
    const Property = struct {
        generator: h.StringGenerator,
        pub fn check(self: @This(), tc: *h.TestCase) !void {
            var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
            try t.expectError(error.OutOfMemory, tc.bytes(failing.allocator(), .{ .min = 3, .max = 3 }));
            try t.expectError(error.OutOfMemory, tc.text(failing.allocator(), self.generator));
            const value = try tc.text(t.allocator, self.generator);
            defer t.allocator.free(value);
            try t.expectEqual(@as(usize, 3), value.len);
        }
    };
    var result = try h.run(settings, Property{ .generator = generator }, .{});
    defer result.deinit();
    try t.expectEqual(h.Status.passed, try result.status());
}
