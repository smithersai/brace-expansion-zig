const std = @import("std");
const braces = @import("brace_expansion");

test "expand in source order" {
    var result = try braces.expand(std.testing.allocator, "src/{x,y}.{ts,zig}", .{});
    defer result.deinit();
    try std.testing.expectEqual(4, result.items.len);
    try std.testing.expectEqualStrings("src/y.ts", result.items[2]);
}
