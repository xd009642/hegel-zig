const std = @import("std");
const hegel = @import("hegel");

const ReverseTwice = struct {
    allocator: std.mem.Allocator,

    pub fn check(self: ReverseTwice, tc: *hegel.TestCase) !void {
        const original = try tc.bytes(self.allocator, .{ .max = 256 });
        defer self.allocator.free(original);
        const reversed = try self.allocator.dupe(u8, original);
        defer self.allocator.free(reversed);
        std.mem.reverse(u8, reversed);
        std.mem.reverse(u8, reversed);
        try tc.expect(std.mem.eql(u8, original, reversed), @src());
    }
};

pub fn main() !void {
    try hegel.check(.{ .test_cases = 200, .database = .disabled }, ReverseTwice{ .allocator = std.heap.page_allocator });
    std.debug.print("200 reverse-twice examples passed.\n", .{});
}
