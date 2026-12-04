//! Opt-in isolated managed-U32 RC proof using the real pinned gc-rc archive.
//! The store is not a Daslang allocator, accepts no raw stock pointers, and
//! is intentionally private, bounded, single-threaded and non-copyable by
//! convention. All externally retained ownership is represented by distinct
//! checked tokens, never a raw KX object pointer.
const std = @import("std");
const kx = @import("kxgc");

extern fn rt_gc_collect() void;
extern fn rt_gc_name() [*:0]const u8;
extern fn rt_gc_stats(out: *kx.Stats) void;
const managed = @import("managed_store.zig");
const Store = managed.Store;
const Handle = managed.Handle;
const Counters = managed.Counters;
const counters = managed.counters;
fn require(ok: bool) !void {
    if (!ok) return error.InvariantFailed;
}
fn expectErr(expected: anyerror, result: anytype) !void {
    if (result) |_| return error.ExpectedRejection else |err| try require(err == expected);
}
fn equalCounts(before: Counters, allocs: i64, frees: i64) !void {
    const after = counters();
    try require(after.allocated - before.allocated == allocs and after.freed - before.freed == frees and after.live == before.live + allocs - frees and after.pauses == before.pauses);
}

fn scopedValue(store: *Store, b: u32) !u32 {
    var owner: ?Handle = try store.allocate(b);
    defer store.release(&owner) catch @panic("scope cleanup failed");
    try store.write(owner.?, b +% 1);
    return store.read(owner.?);
}
fn managedChecksum(store: *Store, a: u32, b: u32) !u32 {
    var owner: ?Handle = try store.allocate(a);
    defer if (owner != null) store.release(&owner) catch @panic("owner cleanup failed");
    var alias: ?Handle = try store.borrow(owner.?);
    defer if (alias != null) store.closeBorrow(&alias) catch @panic("borrow cleanup failed");
    try store.write(owner.?, a +% b);
    const first = try store.readBorrow(alias.?);
    const stale_alias = alias.?;
    try store.closeBorrow(&alias);
    try store.release(&owner);
    try require(owner == null and alias == null);
    try expectErr(error.StaleHandle, store.readBorrow(stale_alias));
    return first +% try scopedValue(store, b);
}
fn errorScope(store: *Store) !void {
    var owner: ?Handle = try store.allocate(99);
    defer store.release(&owner) catch @panic("error scope cleanup failed");
    var borrow: ?Handle = try store.borrow(owner.?);
    defer store.closeBorrow(&borrow) catch @panic("error borrow cleanup failed");
    return error.IntentionalScopeError;
}
fn ownershipChecks(store: *Store) !void {
    const before = counters();
    const f = managed.finalizations();
    var original: ?Handle = try store.allocate(7);
    const stale = original.?;
    var borrowed: ?Handle = try store.borrow(original.?);
    try require(try store.refs(original.?) == 1);
    try store.writeBorrow(borrowed.?, 8);
    try require(try store.read(original.?) == 8);
    try expectErr(error.OutstandingBorrow, store.release(&original));
    try expectErr(error.LiveOwnership, store.close());
    var wrong_kind: ?Handle = borrowed;
    try expectErr(error.WrongHandleKind, store.release(&wrong_kind));
    wrong_kind.?.kind = .owner;
    try expectErr(error.StaleHandle, store.release(&wrong_kind));
    const stale_borrow = borrowed.?;
    try store.closeBorrow(&borrowed);
    try expectErr(error.AlreadyReleased, store.closeBorrow(&borrowed));
    try expectErr(error.StaleHandle, store.readBorrow(stale_borrow));
    var retained: ?Handle = try store.retain(original.?);
    try require(retained.?.slot != original.?.slot and try store.refs(original.?) == 2);
    try store.release(&original);
    try require(original == null and try store.refs(retained.?) == 1 and try store.read(retained.?) == 8);
    try equalCounts(before, 1, 0);
    try expectErr(error.AlreadyReleased, store.release(&original));
    var copied: ?Handle = stale;
    try expectErr(error.StaleHandle, store.release(&copied));
    try require(try store.refs(retained.?) == 1);
    try store.release(&retained);
    try equalCounts(before, 1, 1);
    try require(managed.finalizations() - f == 1);
    // Reuse slots with fresh generations; old tokens never become live again.
    var fresh: ?Handle = try store.allocate(10);
    try require(fresh.?.slot == stale.slot and fresh.?.generation != stale.generation);
    try expectErr(error.StaleHandle, store.read(stale));
    var foreign = try Store.init();
    try expectErr(error.ForeignDomain, foreign.read(fresh.?));
    var other: ?Handle = try foreign.allocate(20);
    try expectErr(error.ForeignDomain, store.read(other.?));
    try expectErr(error.InvalidHandle, store.read(.{ .domain = store.domain, .kind = .owner, .slot = 999, .generation = 1 }));
    try foreign.release(&other);
    try foreign.close();
    try store.release(&fresh);
    try expectErr(error.IntentionalScopeError, errorScope(store));
    try equalCounts(before, 4, 4);
    try require(managed.finalizations() - f == 4);
}

fn capacityChecks(store: *Store) !void {
    const before = counters();
    const f = managed.finalizations();
    var owners: [16]?Handle = @splat(null);
    owners[0] = try store.allocate(123);
    for (owners[1..]) |*slot| slot.* = try store.retain(owners[0].?);
    try require(try store.refs(owners[0].?) == owners.len);
    try expectErr(error.Capacity, store.retain(owners[0].?));
    try expectErr(error.Capacity, store.allocate(5));
    try require(try store.refs(owners[0].?) == owners.len);
    var borrows: [16]?Handle = @splat(null);
    for (&borrows) |*slot| slot.* = try store.borrow(owners[0].?);
    try expectErr(error.Capacity, store.borrow(owners[0].?));
    try expectErr(error.OutstandingBorrow, store.release(&owners[0]));
    for (&borrows) |*slot| try store.closeBorrow(slot);
    for (&owners) |*slot| try store.release(slot);
    try equalCounts(before, 1, 1);
    try require(managed.finalizations() - f == 1);
}

pub fn main(_: std.process.Init) !void {
    try require(std.mem.eql(u8, std.mem.span(rt_gc_name()), "rc"));
    const start = counters();
    try require(start.live == 0 and start.allocated == 0 and start.freed == 0);
    var store = try Store.init();
    const before = counters();
    const f = managed.finalizations();
    const edges = [_]u32{ 0, 1, 2, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff };
    const samples = [_][2]u32{ .{ 40, 2 }, .{ 0xffffffff, 1 }, .{ 7, 13 } };
    var checks: usize = 0;
    for (samples) |pair| {
        try require(try managedChecksum(&store, pair[0], pair[1]) == pair[0] +% pair[1] +% pair[1] +% 1);
        checks += 1;
        try require(counters().live == 0);
    }
    for (edges) |a| for (edges) |b| {
        try require(try managedChecksum(&store, a, b) == a +% b +% b +% 1);
        checks += 1;
        try require(counters().live == 0);
    };
    try require(checks == 52);
    try equalCounts(before, 104, 104);
    try require(managed.finalizations() - f == 104);
    std.debug.print("managed fixture: {d} stock-equivalent checksums, 104 real RC alloc/free, 104 finalizations, live=0 (PASS)\n", .{checks});
    try ownershipChecks(&store);
    try capacityChecks(&store);
    try store.close();
    rt_gc_collect();
    var stats: kx.Stats = undefined;
    rt_gc_stats(&stats);
    const end = counters();
    try require(end.allocated == 109 and end.freed == 109 and end.live == 0 and end.pauses == 0 and managed.finalizations() == 109 and stats.collections == 0 and stats.reclaimed == 0);
    std.debug.print("ZGC rc managed-only: actual alloc={d} free={d} finalizations={d} live={d}; retain/borrow/stale/foreign/capacity/cleanup gates PASS\n", .{ end.allocated, end.freed, managed.finalizations(), end.live });
}
