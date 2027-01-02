//! Bounded expansion of brace alternatives and ranges for path patterns.
const std = @import("std");
const matcher = @import("balanced_match");
const Sequence = @import("sequence.zig").Sequence;
const Allocator = std.mem.Allocator;
const Text = []const u8;

pub const Limits = struct {
    max_results: usize = 100_000,
    /// Per-list byte budget before decoding escapes.
    max_bytes: usize = 4_000_000,
    /// Maximum nesting of visited lists and ranges. A top-level group counts as one.
    max_depth: u8 = 64,
    max_work: usize = 20_000_000,
};

pub const Error = error{ OutOfMemory, WorkLimit, DepthLimit };

/// The caller owns the result and must call deinit once, even for an empty list.
pub const Expansion = struct {
    allocator: Allocator,
    items: []const Text,

    pub fn deinit(self: *Expansion) void {
        for (self.items) |s| self.allocator.free(s);
        self.allocator.free(self.items);
        self.* = undefined;
    }
};

/// Return expansions in shell order. Count and byte limits apply to each stage.
/// Depth and work exhaustion fail explicitly, without returning partial data.
pub fn expand(allocator: Allocator, pattern: Text, limits: Limits) Error!Expansion {
    return run(allocator, pattern, limits, false) catch |err| switch (err) {
        error.ExpansionLimit => unreachable, // Only strict mode rejects truncated lists.
        else => |other| return other,
    };
}

pub const StrictError = Error || error{ExpansionLimit};

/// Fail if an intermediate or final list would lose an entry to either
/// output limit. Use this when omitting a path changes the build.
pub fn expandStrict(allocator: Allocator, pattern: Text, limits: Limits) StrictError!Expansion {
    return run(allocator, pattern, limits, true);
}

fn run(allocator: Allocator, pattern: Text, limits: Limits, strict: bool) StrictError!Expansion {
    var ctx: Context = .{ .a = allocator, .limits = limits, .work = limits.max_work, .strict = strict };
    if (pattern.len == 0 or limits.max_results == 0) {
        if (strict and pattern.len != 0) return error.ExpansionLimit;
        return .{ .allocator = allocator, .items = &.{} };
    }
    try ctx.spend(pattern.len);
    // Mask only the syntax. Original bytes remain available for literal output.
    const mask = try allocator.dupe(u8, pattern);
    defer allocator.free(mask);
    if (std.mem.startsWith(u8, pattern, "{}")) @memset(mask[0..2], 0);
    var i: usize = 0;
    while (i + 1 < mask.len) : (i += 1) {
        if (mask[i] == '\\' and escapable(mask[i + 1])) {
            @memset(mask[i..][0..2], 0);
            i += 1;
        }
    }
    var results = try ctx.group(pattern, mask, 0);
    defer results.deinit();
    // Preserve quoting through all nested re-expansions. An escaped period
    // cannot become an operator when two nested choices are joined.
    for (results.values.items) |*item| {
        if (std.mem.findScalar(u8, item.*, '\\') != null) {
            const decoded = try literal(allocator, item.*);
            allocator.free(item.*);
            item.* = decoded;
        }
    }
    return .{ .allocator = allocator, .items = try results.values.toOwnedSlice(allocator) };
}

// Extend a matched variable through adjacent flat variables. Leave nested
// or unmatched braces to the balanced matcher and its fallback rules.
fn variableRunEnd(mask: Text, after: usize) usize {
    var stop = after;
    while (std.mem.startsWith(u8, mask[stop..], "$" ++ "{")) {
        var i = stop + 2;
        while (i < mask.len and mask[i] != '{' and mask[i] != '}') : (i += 1) {}
        if (i == mask.len or mask[i] == '{') break;
        stop = i + 1;
    }
    return stop;
}

fn commaSetFollows(text: Text) bool {
    var close = false;
    var i = text.len;
    while (i > 0) {
        i -= 1;
        switch (text[i]) {
            '}' => close = true,
            0xe2 => if (std.mem.startsWith(u8, text[i..], "\u{2028}") or
                std.mem.startsWith(u8, text[i..], "\u{2029}"))
            {
                close = false;
            },
            '\n', '\r' => close = false,
            ',' => if (close and text[i + 1] != ',') return true,
            else => {},
        }
    }
    return false;
}

fn escapable(c: u8) bool {
    return switch (c) {
        '\\', '{', '}', '.', ',' => true,
        else => false,
    };
}

fn literal(a: Allocator, text: Text) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    try bytes.ensureTotalCapacity(a, text.len);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\' and i + 1 < text.len and escapable(text[i + 1])) i += 1;
        bytes.appendAssumeCapacity(text[i]);
    }
    return bytes.toOwnedSlice(a);
}

const List = struct {
    ctx: *Context,
    values: std.ArrayList(Text) = .empty,
    bytes: usize = 0,

    fn deinit(self: *List) void {
        for (self.values.items) |s| self.ctx.a.free(s);
        self.values.deinit(self.ctx.a);
    }

    fn full(self: List) bool {
        return self.values.items.len >= self.ctx.limits.max_results;
    }

    // Take ownership on success, rejection and error alike.
    fn push(self: *List, value: Text) StrictError!bool {
        errdefer self.ctx.a.free(value);
        if (self.full() or value.len > self.ctx.limits.max_bytes - self.bytes) {
            if (self.ctx.strict) return error.ExpansionLimit;
            self.ctx.a.free(value);
            return false;
        }
        try self.ctx.spend(value.len + 1);
        try self.values.append(self.ctx.a, value);
        self.bytes += value.len;
        return true;
    }

    fn sequence(self: *List, range: Sequence) StrictError!bool {
        // A range inside a wrapped member has its own byte budget before
        // its words join the outer list. Track both without copying a list.
        const start = self.bytes;
        var it = range;
        while (!self.full()) {
            const word = try it.next(self.ctx.a) orelse return true;
            if (word.len > self.ctx.limits.max_bytes - (self.bytes - start)) {
                self.ctx.a.free(word);
                if (self.ctx.strict) return error.ExpansionLimit;
                return true; // This range ended. A later sibling can still fit.
            }
            if (!try self.push(word)) return false;
        }
        if (!self.ctx.strict) return false;
        if (it.hasNext()) return error.ExpansionLimit;
        // A complete range can fill the list exactly. Keep checking later
        // alternatives so an omitted sibling cannot pass as an exact fit.
        return true;
    }

    fn combine(self: *List, middle: Text, choices: []const Text, drop_empty: bool) StrictError!void {
        const ctx = self.ctx;
        var out: List = .{ .ctx = ctx };
        errdefer out.deinit();
        outer: for (self.values.items) |prefix| {
            for (choices) |suffix| {
                try ctx.spend(1);
                if (drop_empty and prefix.len == 0 and middle.len == 0 and suffix.len == 0) continue;
                if (out.full()) {
                    if (ctx.strict) return error.ExpansionLimit;
                    break :outer;
                }
                const parts = [_]Text{ prefix, middle, suffix };
                var remaining = ctx.limits.max_bytes - out.bytes;
                for (parts) |part| {
                    if (part.len > remaining) {
                        if (ctx.strict) return error.ExpansionLimit;
                        break :outer;
                    }
                    remaining -= part.len;
                }
                if (!try out.push(try std.mem.concat(ctx.a, u8, &parts))) break :outer;
            }
        }
        self.deinit();
        self.* = out;
    }
};

const Context = struct {
    a: Allocator,
    limits: Limits,
    work: usize,
    strict: bool,

    fn spend(self: *Context, cost: usize) Error!void {
        if (cost > self.work) return error.WorkLimit;
        self.work -= cost;
    }

    fn group(self: *Context, text: Text, mask: []u8, depth: u8) StrictError!List {
        try self.spend(1);
        var acc: List = .{ .ctx = self };
        errdefer acc.deinit();
        _ = try acc.push("");
        var offset: usize = 0;
        var rewrites: usize = 0;
        var drop = false;
        var first = true;
        while (offset < text.len and acc.values.items.len != 0) {
            const remaining = mask[offset..];
            try self.spend(remaining.len);
            const span = matcher.range(self.a, "{", "}", remaining) catch |err| switch (err) {
                error.EmptyDelimiter => unreachable,
                error.OutOfMemory => return error.OutOfMemory,
            };
            if (span == null) break;
            const start = offset + span.?.start;
            const end = offset + span.?.end;
            if (start > offset and text[start - 1] == '$') {
                // Appending the same literal to every prefix can only shorten
                // the list under the byte limit, so combine the whole run once.
                const stop = variableRunEnd(mask, end + 1);
                try acc.combine(text[offset..stop], &.{""}, drop and stop == text.len);
                first = false;
                offset = stop;
                continue;
            }
            const body = mask[start + 1 .. end];
            const seq = Sequence.parse(body);
            if (seq == null and std.mem.findScalar(u8, body, ',') == null) {
                // A comma before another close lets Bash reinterpret {a},b}.
                // Mask this close for the next scan without changing literal bytes.
                const rest = mask[end + 1 ..];
                if (rewrites >= 1000 or !commaSetFollows(rest)) break;
                rewrites += 1;
                mask[end] = 0;
                continue;
            }
            if (depth >= self.limits.max_depth) return error.DepthLimit;
            if (first) drop = depth == 0 and seq == null;
            first = false;
            var choices: List = .{ .ctx = self };
            defer choices.deinit();
            if (seq) |range| {
                _ = try choices.sequence(range);
            } else {
                const skip_empty = drop and end + 1 == text.len and start == offset and acc.bytes == 0;
                try self.members(&choices, text[start + 1 .. end], body, depth + 1, skip_empty);
            }
            try acc.combine(text[offset..start], choices.values.items, drop and end + 1 == text.len);
            offset = end + 1;
        }
        if (offset < text.len) try acc.combine(text[offset..], &.{""}, drop);
        return acc;
    }

    fn members(self: *Context, out: *List, text: Text, mask: []u8, depth: u8, skip_empty: bool) StrictError!void {
        var nesting: usize = 0;
        var start: usize = 0;
        for (0..mask.len + 1) |i| {
            if (i != mask.len) switch (mask[i]) {
                '{' => {
                    nesting += 1;
                    continue;
                },
                '}' => {
                    nesting -|= 1;
                    continue;
                },
                ',' => if (nesting != 0) continue,
                else => continue,
            };
            // A comma only inside a nested group keeps the outer braces.
            const wrap = i == mask.len and start == 0;
            var part = try self.group(text[start..i], mask[start..i], depth);
            defer part.deinit();
            for (part.values.items) |s| {
                if (wrap and part.values.items.len > 1) {
                    // {{1,2}..3} produces two new sequence expressions.
                    if (Sequence.parse(s)) |seq| {
                        if (!try out.sequence(seq)) return;
                        continue;
                    }
                }
                if (!wrap and skip_empty and s.len == 0) continue;
                // An oversized wrapped member contributes nothing. A member
                // that fits alone but overfills the shared list ends it.
                if (wrap and self.limits.max_bytes - s.len < 2) {
                    if (self.strict) return error.ExpansionLimit;
                    continue;
                }
                const value = if (wrap) try std.mem.concat(self.a, u8, &.{ "{", s, "}" }) else try self.a.dupe(u8, s);
                if (!try out.push(value)) return;
                // In strict mode the next member might be empty and skipped.
                if (!self.strict and out.full()) return;
            }
            start = i + 1;
        }
    }
};

const t = std.testing;

fn check(pattern: Text, expected: []const Text, limits: Limits) !void {
    var result = try expand(t.allocator, pattern, limits);
    defer result.deinit();
    try t.expectEqualDeep(expected, result.items);
}

test "nested alternatives combine left to right without sorting" {
    try check("src/{foo,{x,y}}.{ts,zig}", &.{ "src/foo.ts", "src/foo.zig", "src/x.ts", "src/x.zig", "src/y.ts", "src/y.zig" }, .{});
    try check("src/{{a,b}..c}.zig", &.{ "src/a.zig", "src/b.zig", "src/c.zig", "src/b.zig", "src/c.zig" }, .{});
    try check("{{1,2}..3}", &.{"{1..3}"}, .{ .max_results = 1 });
    try check("{{1,2}\\..3}", &.{ "{1..3}", "{2..3}" }, .{});
    try check("{{,a}}", &.{ "{}", "{a}" }, .{});
    try check("{{a,b}}", &.{ "{a}", "{b}" }, .{});
    try check("{,a,,b,}", &.{ "a", "b" }, .{});
    try check("", &.{}, .{});
    try check("x{,}y", &.{ "xy", "xy" }, .{});
}

test "wrapped members spend their own byte budget before the shared budget" {
    try check("{{abc,d}}", &.{"{d}"}, .{ .max_bytes = 4 });
    try check("{{abc,d}}", &.{"{abc}"}, .{ .max_bytes = 5 });
    try check("{{abc,d}}", &.{ "{abc}", "{d}" }, .{ .max_bytes = 8 });
    try check("{{a,bcd,e}}", &.{"{a}"}, .{ .max_bytes = 5 });
    const words = &[_]Text{ "10", "11", "12", "13", "14", "1" };
    try check("{{10,1}..16}", words, .{ .max_bytes = 11 });
    try check("{{10..16},1}", words, .{ .max_bytes = 11 });
    try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, "{{abc,d}}", .{ .max_bytes = 4 }));
    try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, "{{10,1}..16}", .{ .max_bytes = 11 }));
}

test "signed padding, descending steps and letters" {
    try check("{-02..2}", &.{ "-02", "-01", "000", "001", "002" }, .{});
    try check("{5..1..-2}", &.{ "5", "3", "1" }, .{});
    try check("{c..a..0}", &.{ "c", "b", "a" }, .{});
    try check("{2..10..4}", &.{ "2", "6", "10" }, .{});
}

test "literal escapes, unmatched delimiters and shell variables" {
    try check("a\\{b,c\\}", &.{"a{b,c}"}, .{});
    try check("{x\\,y,z}", &.{ "x,y", "z" }, .{});
    try check("a{{x,y}", &.{ "a{x", "a{y" }, .{});
    try check("$" ++ "{x,y}{a,b}", &.{ "$" ++ "{x,y}a", "$" ++ "{x,y}b" }, .{});
    try check("{abc}{1,2}", &.{ "{abc}1", "{abc}2" }, .{});
    try check("{a},b}", &.{ "a}", "b" }, .{});
}

test "unmatched closing braces cannot complete a list across Unicode line breaks" {
    try check("{a},x\u{2028}}", &.{"{a},x\u{2028}}"}, .{});
    try check("{a},x\u{2029}}", &.{"{a},x\u{2029}}"}, .{});
    try check("{a},x\u{202f}}", &.{ "a}", "x\u{202f}" }, .{});
}

test "shell variable runs respect escapes, matcher fallback and output limits" {
    const x = "$" ++ "{x}";
    const pair = x ++ "$" ++ "{a,b}";
    try check("p" ++ pair ++ "{1..2}", &.{ "p" ++ pair ++ "1", "p" ++ pair ++ "2" }, .{});
    try check(x ++ "$" ++ "{a\\}{x,y}}", &.{x ++ "$" ++ "{a}{x,y}}"}, .{ .max_depth = 0 });
    const open = x ++ "$" ++ "{oops";
    try check(open ++ "{a,b}", &.{ open ++ "a", open ++ "b" }, .{});
    try check("{a,b}" ++ x ++ x, &.{"a" ++ x ++ x}, .{ .max_bytes = 17 });
    try check(x ++ x, &.{}, .{ .max_bytes = 7 });
}

test "adjacent shell variables fit the default work budget" {
    const variable = "$" ++ "{x}";
    var pattern: [2235 * variable.len]u8 = undefined;
    for (0..2235) |i| @memcpy(pattern[i * variable.len ..][0..variable.len], variable);
    try check(&pattern, &.{&pattern}, .{});
}

test "a list expands after 1000 rewrites and stays literal when one more is needed" {
    const group = "{a}";
    const list = "{b,c}";
    const prefix_len = 1000 * group.len;
    var over: [group.len + prefix_len + list.len]u8 = undefined;
    for (0..1001) |i| @memcpy(over[i * group.len ..][0..group.len], group);
    @memcpy(over[group.len + prefix_len ..], list);

    // Dropping the first group leaves exactly 1000 before the list.
    const within = over[group.len..];
    var first: [prefix_len + 1]u8 = undefined;
    @memcpy(first[0..prefix_len], within[0..prefix_len]);
    first[prefix_len] = 'b';
    var second = first;
    second[prefix_len] = 'c';
    try check(within, &.{ &first, &second }, .{});
    try check(&over, &.{&over}, .{});
}

test "output limits apply at each stage and work exhaustion is explicit" {
    try check("{a,,b,c}", &.{ "a", "b" }, .{ .max_results = 2 });
    try check("{a,bc,d}", &.{"a"}, .{ .max_bytes = 2 });
    try check("{a,bcd,d}", &.{ "a", "d" }, .{ .max_bytes = 2 });
    try check("\\,", &.{}, .{ .max_bytes = 1 });
    try check("\\,", &.{","}, .{ .max_bytes = 2 });
    try check("{1..1000000}", &.{ "1", "2", "3" }, .{ .max_results = 3 });
    try check("{,a}{,,b}", &.{"b"}, .{ .max_results = 1 });
    try check("{,a}{,,b}", &.{ "a", "a" }, .{ .max_results = 2 });
    try check("{,a}{,,b}", &.{ "b", "a", "a" }, .{ .max_results = 3 });
    try t.expectError(error.WorkLimit, expand(t.allocator, "{a,b}", .{ .max_work = 2 }));
}

test "a rejected literal fits without allocating a second copy" {
    const pattern: [4096]u8 = @splat('x');
    var storage: [6144]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    var result = try expand(fixed.allocator(), &pattern, .{ .max_bytes = 1 });
    defer result.deinit();
    try t.expectEqual(0, result.items.len);
}

test "products stop at the first combination over the byte budget" {
    try check("{a,b}-{x,yy,z}", &.{ "a-x", "a-yy" }, .{ .max_bytes = 7 });
    try check("{a,b}-{x,yy,z}", &.{"a-x"}, .{ .max_bytes = 6 });
    try t.expectError(error.WorkLimit, expand(t.allocator, "xx", .{ .max_bytes = 1, .max_work = 6 }));
}

fn checkDepth(comptime group: Text, expected: []const Text) !void {
    try t.expectError(error.DepthLimit, expand(t.allocator, group, .{ .max_depth = 0 }));
    try check(group, expected, .{ .max_depth = 1 });
    try t.expectError(error.DepthLimit, expand(t.allocator, "{x," ++ group ++ "}", .{ .max_depth = 1 }));

    // Each surrounding list adds one level and an empty choice.
    const deepest = comptime blk: {
        var nested: Text = group;
        for (0..63) |_| nested = "{," ++ nested ++ "}";
        break :blk nested;
    };
    try check(deepest, expected, .{});
    try t.expectError(error.DepthLimit, expand(t.allocator, "{," ++ deepest ++ "}", .{}));
}

test "lists and ranges count equally toward nesting depth" {
    try checkDepth("{a,b}", &.{ "a", "b" });
    try checkDepth("{1..2}", &.{ "1", "2" });
    try checkDepth("{a..b}", &.{ "a", "b" });
    try t.expectError(error.DepthLimit, expand(t.allocator, "{{a,b}}", .{ .max_depth = 1 }));
    try check("{x,{1..2}}", &.{"x"}, .{ .max_depth = 1, .max_results = 1 });
    try check("{literal}", &.{"{literal}"}, .{ .max_depth = 0 });
    try check("{1..2}{a..b}", &.{ "1a", "1b", "2a", "2b" }, .{ .max_depth = 1 });
}

fn allocationCase(a: Allocator) !void {
    var result = try expand(a, "ab{c,{1..2}}\\,d", .{});
    defer result.deinit();
    try t.expectEqual(3, result.items.len);
    try t.expectEqualStrings("ab2,d", result.items[2]);
}

fn workLimitCase(a: Allocator, budget: usize) !void {
    // Exhaust the budget while adding the last result, then allow exactly
    // enough work to return all three. Both paths must unwind on OOM.
    var result = expand(a, "{1..3}", .{ .max_work = budget }) catch |err| switch (err) {
        error.WorkLimit => return t.expectEqual(28, budget),
        else => return err,
    };
    defer result.deinit();
    try t.expectEqual(29, budget);
    try t.expectEqualDeep(@as([]const Text, &.{ "1", "2", "3" }), result.items);
}

test "all intermediate buffers are released on failure" {
    try t.checkAllAllocationFailures(t.allocator, allocationCase, .{});
    try t.checkAllAllocationFailures(t.allocator, workLimitCase, .{28});
    try t.checkAllAllocationFailures(t.allocator, workLimitCase, .{29});
}

test "only exact JavaScript integers become numeric sequences" {
    try check("{9007199254740990..9007199254740991}", &.{ "9007199254740990", "9007199254740991" }, .{});
    try check("{-9007199254740991..0..9007199254740991}", &.{ "-9007199254740991", "0" }, .{});
    for ([_]Text{ "{0..9007199254740992}", "{-9223372036854775808..0}", "{1..2..9007199254740992}" }) |pattern| {
        try check(pattern, &.{pattern}, .{ .max_results = 2 });
    }
}

test {
    _ = @import("tests.zig");
}

test "strict lists reject missing members but allow exact counts and skipped empties" {
    const two: Limits = .{ .max_results = 2 };
    for ([_]Text{ "{a,b,c}", "{3..1}", "{a..c}", "x{a,b}{1,2}", "{{a,b,c},z}", "{{1,2}..3}" }) |pattern| {
        try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, pattern, two));
    }
    for ([_]Text{ "{a,b,}", "{,a,b}", "{3..1..2}", "{1..4..2}", "{a..b}", "{a,b}{1..1}" }) |pattern| {
        var result = try expandStrict(t.allocator, pattern, two);
        defer result.deinit();
        try t.expectEqual(2, result.items.len);
    }
    try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, "x", .{ .max_results = 0 }));
    var empty = try expandStrict(t.allocator, "", .{ .max_results = 0 });
    defer empty.deinit();
    try t.expectEqual(0, empty.items.len);
}

test "strict byte limits include intermediate and escaped data" {
    for ([_]Text{ "abc", "{a,bcd,d}", "{a,bc}", "{1..3}", "{x,y}z", "🍀", "x\\," }) |pattern| {
        try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, pattern, .{ .max_bytes = 2 }));
    }
    var ok = try expandStrict(t.allocator, "{a,b}", .{ .max_bytes = 2 });
    defer ok.deinit();
    try t.expectEqualStrings("b", ok.items[1]);
    try t.expectError(error.WorkLimit, expandStrict(t.allocator, "{a,b}", .{ .max_work = 1 }));
    try t.expectError(error.DepthLimit, expandStrict(t.allocator, "{a,b}", .{ .max_depth = 0 }));
}

fn strictAllocations(a: Allocator) !void {
    var ok = try expandStrict(a, "{src,lib}/A{2..1}.sol", .{ .max_results = 4 });
    defer ok.deinit();
    try t.expectEqualStrings("lib/A1.sol", ok.items[3]);
    var unexpected = expandStrict(a, "{src,lib}/A{2..1}.sol", .{ .max_results = 3 }) catch |err| {
        if (err == error.ExpansionLimit) return;
        return err;
    };
    defer unexpected.deinit();
    return error.ExpectedExpansionLimit;
}

test "strict expansion releases all storage on failure and on rejection" {
    try t.checkAllAllocationFailures(t.allocator, strictAllocations, .{});
}

test "strict exact-fit range checks every remaining alternative" {
    const nested = "{{1,2}..3}";
    for (0..5) |n| {
        try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, nested, .{ .max_results = n }));
    }
    try t.expectError(error.ExpansionLimit, expandStrict(t.allocator, "{{1,a}..2}", .{ .max_results = 2 }));
    var all = try expandStrict(t.allocator, nested, .{ .max_results = 5 });
    defer all.deinit();
    try t.expectEqualDeep(@as([]const Text, &.{ "1", "2", "3", "2", "3" }), all.items);
    try check(nested, &.{ "1", "2", "3" }, .{ .max_results = 3 });
}
