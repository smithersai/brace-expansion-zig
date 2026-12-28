const std = @import("std");
const braces = @import("brace_expansion");
const t = std.testing;

test "decimal expansion agrees with Lean at both safe integer endpoints" {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("model_cases"), '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        errdefer std.debug.print("sequence case: {s}\n", .{line});
        const sep = std.mem.findScalar(u8, line, '\t') orelse return error.MissingSeparator;
        var result = try braces.expand(t.allocator, line[0..sep], .{ .max_results = 5 });
        defer result.deinit();
        var expected = std.mem.splitScalar(u8, line[sep + 1 ..], ',');
        for (result.items) |actual| {
            try t.expectEqualStrings(expected.next() orelse return error.ExtraWord, actual);
        }
        try t.expect(expected.next() == null);
        count += 1;
    }
    try t.expectEqual(9 * 9 * 11, count);
}
