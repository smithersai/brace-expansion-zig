const std = @import("std");
const braces = @import("brace_expansion");

test "expand in source order" {
    var result = try braces.expand(std.testing.allocator, "src/{x,y}.{ts,zig}", .{});
    defer result.deinit();
    try std.testing.expectEqual(4, result.items.len);
    try std.testing.expectEqualStrings("src/y.ts", result.items[2]);
}

test "refuse an incomplete source list without changing the compatibility API" {
    const a = std.testing.allocator;
    const pattern = "{src,lib}/A{1..2}.sol";
    try std.testing.expectError(error.ExpansionLimit, braces.expandStrict(a, pattern, .{ .max_results = 3 }));
    var prefix = try braces.expand(a, pattern, .{ .max_results = 3 });
    defer prefix.deinit();
    try std.testing.expectEqual(3, prefix.items.len);
}
