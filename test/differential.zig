const std = @import("std");
const braces = @import("brace_expansion");
const t = std.testing;
const Case = struct { pattern: []const u8, expected: []const []const u8 };

test "compare with the pinned brace-expansion package" {
    var cases = std.mem.tokenizeScalar(u8, @embedFile("vectors.jsonl"), '\n');
    var count: usize = 0;
    while (cases.next()) |line| {
        errdefer std.debug.print("mismatch: {s}\n", .{line});
        const c = try std.json.parseFromSlice(Case, t.allocator, line, .{});
        defer c.deinit();
        var actual = try braces.expand(t.allocator, c.value.pattern, .{});
        defer actual.deinit();
        try t.expectEqualDeep(c.value.expected, actual.items);
        count += 1;
    }
    try t.expectEqual(1374, count);
}
