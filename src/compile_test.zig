const std = @import("std");
const aeron = @import("aeron.zig");

test "public wrapper API compiles against the generated bindings" {
    std.testing.refAllDecls(aeron);
    // refAllDecls doesn't descend into types, so Zig would skip unused methods.
    inline for (comptime std.meta.declarations(aeron)) |decl_name| {
        const T = @field(aeron, decl_name);
        if (@TypeOf(T) != type) continue;
        switch (@typeInfo(T)) {
            .@"struct", .@"enum", .@"union", .@"opaque" => std.testing.refAllDecls(T),
            else => {},
        }
    }
}
