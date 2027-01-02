# Brace expansion for Zig

Expand path patterns in order, without running a shell. The library combines comma lists, nested groups, and numeric and letter ranges. Its only runtime dependency is the Zig [literal delimiter matcher](https://github.com/smithersai/balanced-match-zig).

## First run

```sh
git clone https://github.com/smithersai/brace-expansion-zig.git
cd brace-expansion-zig
zig build test --summary all
```

Use Zig 0.17.1. Run `zig build test` from the checkout with network access for the pinned dependency. The tests check ordering, escape handling, resource limits and allocation failures. For example, `src/{x,y}.{ts,zig}` produces `src/x.ts`, `src/x.zig`, `src/y.ts`, `src/y.zig`, in that order.

If the first build cannot download the dependency, check access to GitHub and run `zig build --fetch` before repeating the test. A hash mismatch requires verifying the archive and pinned revision before proceeding.

## Import the library

For a sibling checkout named `brace-expansion-zig`, add this dependency to your project's `build.zig.zon`.

```zig
.dependencies = .{
    .brace_expansion = .{ .path = "../brace-expansion-zig" },
},
```

Use the target and optimization mode from the consuming application in `build.zig`.

```zig
const dep = b.dependency("brace_expansion", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("brace_expansion", dep.module("brace_expansion"));
```

```zig
const std = @import("std");
const braces = @import("brace_expansion");

test "expand in source order" {
    var result = try braces.expand(std.testing.allocator, "src/{x,y}.{ts,zig}", .{});
    defer result.deinit();
    try std.testing.expectEqual(4, result.items.len);
    try std.testing.expectEqualStrings("src/y.ts", result.items[2]);
}
```

Results own their strings. Call `deinit` once on success, including when the result is empty. On failure all temporary storage is released.

## Require the entire list

A partial file list can change a build. Use `expandStrict` when every choice
matters. For example, `{src,lib}/A{1..2}.sol` produces four paths. With
`max_results = 3`, `expand` returns three paths and `expandStrict` returns
`error.ExpansionLimit`. [The consumer test](test/consumer.zig) exercises both.

Strict mode applies the count and byte limits to every list, including
intermediate products. It accepts exact fits. A nonempty pattern with a
zero result budget fails immediately. An empty pattern returns an empty
list. Depth and work limits keep their existing errors. Both APIs use
the same syntax and ownership rules.

## Compatibility and bounds

The reference is [brace-expansion 5.0.13](https://github.com/juliangruber/brace-expansion/tree/420ede4ada8375a94c8afa31d62fc038da44b9a1). Escaped braces, commas, periods and backslashes retain their literal meaning. Nested alternatives preserve ordering and duplicate results. Decimal ranges support signed integers through the JavaScript safe integer range. Letter endpoints must be ASCII letters. A zero step means one.

Each intermediate and final list holds at most 100,000 results and 4,000,000 bytes by default. Truncating intermediate lists can yield fewer results than the limit or change which results appear first. For example, `{,a}{,,b}` yields `["b"]`, `["a", "a"]` and `["b", "a", "a"]` with `max_results` set to 1, 2 and 3 respectively. Empty choices can use up intermediate slots even when the final expansion drops empty strings.

`max_bytes` counts bytes before decoding escapes, so the literal comma in `\,` takes two bytes. Unicode patterns can reach the limit earlier than JavaScript's UTF-16 limit. With a two-byte budget, `{a,bcd,d}` yields `["a", "d"]` because `bcd` exceeds the budget for its own list. In `{a,bc,d}`, `bc` fits on its own but exceeds the space left after `a`, so the combined list stops at `["a"]`.

`max_depth` counts only lists and ranges visited during expansion, starting at one for a top-level group. Expanding all of `{x,{1..2}}` requires depth two, while `{x,y}{1..2}` requires only one. With `max_results` and `max_depth` both set to 1, `{x,{1..2}}` returns `["x"]` before visiting the range.

Exceeding the default depth of 64 returns `error.DepthLimit`. Exceeding the default work budget of 20,000,000 returns `error.WorkLimit`. Adjacent shell variables such as `${x}${y}` stay literal. The library copies a run of these simple variables once per prefix, so long runs use less work than in earlier versions. Adjust the fields of `Limits` for smaller workloads. Memory allocation failure returns `error.OutOfMemory`.

For a group without a comma or range, the scanner may treat its closing brace as literal text and look for a list farther ahead. For example, `{a},b}` expands to `a}` and `b`. The scanner allows 1,000 such rewrites per group, including the outer pattern. If another rewrite is needed, the remaining text stays literal. This fixed limit returns no error and is independent of `Limits`.

In Zig, 1,000 copies of `{a}` followed by `{b,c}` produce two results, one ending in `b` and one in `c`. With 1,001 copies the entire pattern stays literal. The npm reference has different limits. For this pattern, brace-expansion 5.0.13 with default options expands 796 copies and returns the input unchanged at 797 copies.

## Verify and upgrade

The unit tests derive expected results by index for 6,370 nested products across signed ranges, escaped commas, duplicates and truncation boundaries. Run `zig build test --fuzz=100K -Doptimize=ReleaseSafe` to exercise a wider range of signed endpoints and strides against the same model.

With Lean 4.35.0 on the path, `zig build test-model` checks [the signed range model](test/Sequence.lean) and compares 891 expansions, capped at five results each, against Zig. The proofs cover the loop guard, strict progress and the final increment's fit in a signed 64-bit integer. They assume parsed decimal values in the supported domain. The comparison checks parsing and formatting for unpadded inputs as well.

Run `./test/check.sh` on Linux with Zig 0.17.1, Node 24 and npm. It checks formatting and unit tests, runs the example above as a separate package, installs the locked TypeScript reference, and compares 1,518 cases, including six ASCII patterns at 24 byte limits. To run just the consumer test from the checkout, use `(cd test && zig build test --summary all)`. The `zig build differential` step requires fresh vectors in `test/vectors.jsonl`. Before running it on its own, install the reference with `npm ci --prefix test --ignore-scripts --no-audit --no-fund`, then run the generator with `node test/oracle.mjs`. Repeat both commands after cleanup and after any change to the oracle or its locked packages. Generated test vectors and npm dependencies stay outside the shipped module. Clean up by removing `test/node_modules`, `test/vectors.jsonl`, `.zig-cache` and `test/.zig-cache`.

When upgrading from [9977561](https://github.com/smithersai/brace-expansion-zig/commit/9977561f57daec19a696b4852f358216c6a697db), check limits on wrapped alternatives. With `.max_bytes = 4`, `{{abc,d}}` now yields `["{d}"]` because `{abc}` exceeds its own budget. At five bytes the first member fits and fills the shared list, so the result is `["{abc}"]`. For `{{10,1}..16}` with eleven bytes the first range contributes `10` through `14`. The second contributes `1`. Use `expandStrict` to reject truncation in either list.

For reproducible builds, pin the checkout in your project. An upgrade should repeat the consumer test and compare expansion results for your own patterns. Earlier checkouts allowed a range one level beyond `max_depth`. Check for `error.DepthLimit` when upgrading patterns at that boundary. Revert the pin to roll back. The library persists no data.
