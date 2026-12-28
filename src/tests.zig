const std = @import("std");
const braces = @import("root.zig");
const t = std.testing;

// Each outer choice has three suffixes, including a quoted comma and a
// duplicate. A nonempty prefix avoids the special empty-result rule.
// Derive the item at each index directly instead of expanding sublists.
fn checkProduct(first: i16, last: i16, step: i16, limit: usize) !void {
    var buf: [64]u8 = undefined;
    const pattern = try std.fmt.bufPrint(&buf, "p{{L,{{{d}..{d}..{d}}}}}{{x,\\,,x}}", .{ first, last, step });
    var storage: [65536]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    var result = try braces.expand(fixed.allocator(), pattern, .{ .max_results = limit });
    defer result.deinit();
    @memset(&buf, 0); // Expansion owns all bytes, even after truncation.

    const stride = @max(1, @abs(step));
    const count: usize = 1 + @abs(last - first) / stride;
    const suffixes = "x,x";
    try t.expectEqual(@min(limit, (count + 1) * suffixes.len), result.items.len);
    for (result.items, 0..) |actual, i| {
        const group = i / suffixes.len;
        const suffix = suffixes[i % suffixes.len];
        var expected: [16]u8 = undefined;
        if (group == 0) {
            try t.expectEqualSlices(u8, &.{ 'p', 'L', suffix }, actual);
        } else {
            const offset: i16 = @intCast((group - 1) * stride);
            const value = if (first <= last) first + offset else first - offset;
            try t.expectEqualStrings(try std.fmt.bufPrint(&expected, "p{d}{c}", .{ value, suffix }), actual);
        }
    }
}

test "ordered nested products at every result cutoff through the final duplicate" {
    for (0..7) |i| {
        for (0..7) |j| {
            for (0..5) |k| {
                for (0..26) |limit| {
                    try checkProduct(@as(i16, @intCast(i)) - 3, @as(i16, @intCast(j)) - 3, @as(i16, @intCast(k)) - 2, limit);
                }
            }
        }
    }
}

fn fuzzProduct(_: void, smith: *t.Smith) !void {
    const first = smith.value(i8);
    const last = smith.value(i8);
    const step = smith.value(i8);
    try checkProduct(first, last, step, smith.index(26));
}

test "fuzz signed ranges, quoted suffixes and truncated products" {
    try t.fuzz({}, fuzzProduct, .{});
}
