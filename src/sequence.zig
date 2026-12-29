//! Recognize decimal and ASCII-letter sequences without evaluating expressions.
const std = @import("std");
const Text = []const u8;

pub const Sequence = struct {
    current: i64,
    last: i64,
    delta: i64,
    width: usize,
    alpha: bool,

    pub fn parse(body: Text) ?Sequence {
        var parts = std.mem.splitSequence(u8, body, "..");
        const start = parts.next() orelse return null;
        const end = parts.next() orelse return null;
        const step = parts.next() orelse "1";
        if (parts.next() != null) return null;
        const alpha = letter(start) and letter(end);
        const x: i64 = if (alpha) start[0] else number(start) orelse return null;
        const y: i64 = if (alpha) end[0] else number(end) orelse return null;
        const stride: i64 = @intCast(@max(1, @abs(number(step) orelse return null)));
        const pad = padded(start) or padded(end) or padded(step);
        return .{ .current = x, .last = y, .delta = if (x <= y) stride else -stride, .width = if (pad) @max(start.len, end.len) else 0, .alpha = alpha };
    }

    pub fn hasNext(self: Sequence) bool {
        return if (self.delta > 0) self.current <= self.last else self.current >= self.last;
    }

    pub fn next(self: *Sequence, allocator: std.mem.Allocator) !?[]u8 {
        const n = self.current;
        if (!self.hasNext()) return null;
        self.current += self.delta;
        if (self.alpha) {
            if (n == '\\') return try allocator.alloc(u8, 0);
            return try allocator.dupe(u8, &.{@intCast(n)});
        }
        var buf: [32]u8 = undefined;
        const digits = std.fmt.bufPrint(&buf, "{d}", .{@abs(n)}) catch unreachable;
        const sign: usize = @intFromBool(n < 0);
        const bytes = try allocator.alloc(u8, @max(digits.len + sign, self.width));
        if (n < 0) bytes[0] = '-';
        const offset = bytes.len - digits.len;
        @memset(bytes[sign..offset], '0');
        @memcpy(bytes[offset..], digits);
        return bytes;
    }
};

fn letter(word: Text) bool {
    return word.len == 1 and std.ascii.isAlphabetic(word[0]);
}

fn unsigned(word: Text) Text {
    return if (word.len > 0 and word[0] == '-') word[1..] else word;
}

fn padded(word: Text) bool {
    const digits = unsigned(word);
    return digits.len > 1 and digits[0] == '0';
}

fn number(word: Text) ?i64 {
    const digits = unsigned(word);
    if (digits.len == 0) return null;
    for (digits) |c| if (!std.ascii.isDigit(c)) return null;
    const n = std.fmt.parseInt(i64, word, 10) catch return null;
    // Keep the supported numeric domain exact in both JavaScript and Zig.
    return if (@abs(n) <= 9007199254740991) n else null;
}
