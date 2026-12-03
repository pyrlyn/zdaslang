//! Explicit experimental command; same provider ownership/build ABI as V4
//! functional probe, with no test oracle or automatic provider selection.
const std = @import("std");
const dispatch = @import("dispatch_probe.zig");
pub fn main(init: std.process.Init) !void {
    return dispatch.runCli(init);
}
