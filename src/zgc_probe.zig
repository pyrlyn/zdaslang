//! Opt-in isolated managed-U32 RC proof using the real pinned gc-rc archive.
//! The store is not a Daslang allocator, accepts no raw stock pointers, and
//! is intentionally private, bounded, single-threaded and non-copyable by
//! convention. All externally retained ownership is represented by distinct
//! checked tokens, never a raw KX object pointer.
const std = @import("std");
const kx = @import("kxgc");

extern fn rt_alloc(size: i64) ?*anyopaque;
extern fn rt_free(pointer: ?*anyopaque, size: i64) void;
extern fn rt_gc_collect() void;
extern fn rt_gc_name() [*:0]const u8;
extern fn rt_gc_stats(out: *kx.Stats) void;
const Counters = extern struct { allocated: i64, freed: i64, live: i64, pauses: i64 };
extern fn zdas_zgc_counters(out: *Counters) void;
fn counters() Counters {
    var out: Counters = undefined;
    zdas_zgc_counters(&out);
    return out;
}

const Pod = extern struct {
    header: u64,
    vtable: *const kx.VTab,
    payload: u32,
    reserved: u32,
};
comptime {
    if (kx.api_version != 1 or @offsetOf(Pod, "header") != 0 or @offsetOf(Pod, "vtable") != kx.VTAB_OFFSET or
        @offsetOf(Pod, "payload") != 16 or @sizeOf(Pod) != 24 or @sizeOf(kx.VTab) != 40) @compileError("wrong pinned KX object layout");
}
var finalized: u64 = 0;
const pod_vtab: kx.VTab = .{ .rel = relObject, .trav = travObject, .relo = reloObject, .freemem = freeObject, .cyclic = null };
fn checkedPod(raw: ?*anyopaque) *Pod {
    const p: *Pod = @ptrCast(@alignCast(raw orelse @panic("null managed object")));
    if (p.vtable != &pod_vtab or p.reserved != 0 or (p.header & ~kx.CNT_MASK) != 0) @panic("invalid managed POD header");
    return p;
}
fn freeObject(raw: ?*anyopaque) callconv(.c) void {
    const p = checkedPod(raw);
    if (p.header != 0) @panic("free with owners");
    finalized += 1;
    rt_free(raw, @sizeOf(Pod));
}
fn relObject(raw: ?*anyopaque) callconv(.c) void {
    const p = checkedPod(raw);
    if (p.header == 0) @panic("double drop reached KX callback");
    p.header -= 1;
    if (p.header == 0) p.vtable.freemem.?(raw);
}
fn travObject(_: ?*anyopaque, _: ?kx.VisitFn) callconv(.c) void {} // no reference fields
fn reloObject(_: ?*anyopaque) callconv(.c) void {} // no owned child fields

const Kind = enum { owner, borrow };
const Handle = struct { domain: u64, slot: u32, generation: u64, kind: Kind };
const ObjectSlot = struct { generation: u64 = 0, pointer: ?*Pod = null };
const OwnerSlot = struct { generation: u64 = 0, object: ?u32 = null, object_generation: u64 = 0, borrows: u32 = 0 };
const BorrowSlot = struct { generation: u64 = 0, owner: ?u32 = null, owner_generation: u64 = 0 };
const max_gen = std.math.maxInt(u64);
var next_domain: u64 = 1;
const Store = struct {
    domain: u64,
    closed: bool = false,
    next_token_generation: u64 = 1,
    objects: [8]ObjectSlot = @splat(.{}),
    owners: [16]OwnerSlot = @splat(.{}),
    borrows: [16]BorrowSlot = @splat(.{}),

    fn init() !Store {
        if (next_domain == max_gen) return error.DomainExhausted;
        const domain = next_domain;
        next_domain += 1;
        return .{ .domain = domain };
    }
    fn live(self: *const Store) !void {
        if (self.closed) return error.Closed;
    }
    fn issue(self: *Store) !u64 {
        // One non-recycling namespace across owner AND borrow tokens. A kind
        // bit change alone cannot alias a different live token in this store.
        if (self.next_token_generation == max_gen) return error.GenerationExhausted;
        const generation = self.next_token_generation;
        self.next_token_generation += 1;
        return generation;
    }
    fn token(self: *const Store, kind: Kind, idx: u32, generation: u64) Handle {
        return .{ .domain = self.domain, .slot = idx, .generation = generation, .kind = kind };
    }
    fn ownerSlot(self: *Store, h: Handle) !*OwnerSlot {
        try self.live();
        if (h.domain != self.domain) return error.ForeignDomain;
        if (h.kind != .owner) return error.WrongHandleKind;
        if (h.slot >= self.owners.len) return error.InvalidHandle;
        const slot = &self.owners[h.slot];
        if (slot.generation != h.generation or slot.object == null) return error.StaleHandle;
        return slot;
    }
    fn object(self: *Store, owner: *const OwnerSlot) *Pod {
        const slot = &self.objects[owner.object.?];
        if (slot.generation != owner.object_generation or slot.pointer == null) @panic("invalid owner/object invariant");
        const p = checkedPod(slot.pointer.?);
        if (p.header == 0) @panic("zero owner count");
        return p;
    }
    fn freeOwner(self: *Store) !u32 {
        for (self.owners, 0..) |slot, i| if (slot.object == null) return @intCast(i);
        return error.Capacity;
    }
    fn allocate(self: *Store, value: u32) !Handle {
        try self.live();
        const oi = try self.freeOwner();
        const obj_idx: u32 = blk: {
            for (self.objects, 0..) |slot, i| if (slot.pointer == null and slot.generation != max_gen) break :blk @intCast(i);
            return error.Capacity;
        };
        const generation = try self.issue();
        const p: *Pod = @ptrCast(@alignCast(rt_alloc(@sizeOf(Pod)) orelse return error.AllocFailed));
        p.* = .{ .header = 1, .vtable = &pod_vtab, .payload = value, .reserved = 0 };
        const obj = &self.objects[obj_idx];
        obj.generation += 1;
        obj.pointer = p;
        const owner = &self.owners[oi];
        owner.generation = generation;
        owner.object = obj_idx;
        owner.object_generation = obj.generation;
        owner.borrows = 0;
        return self.token(.owner, oi, owner.generation);
    }
    fn retain(self: *Store, h: Handle) !Handle {
        const original = try self.ownerSlot(h);
        const p = self.object(original);
        if (p.header == kx.CNT_MASK) return error.RefcountOverflow;
        const oi = try self.freeOwner();
        const generation = try self.issue();
        p.header += 1;
        const owner = &self.owners[oi];
        owner.generation = generation;
        owner.object = original.object;
        owner.object_generation = original.object_generation;
        owner.borrows = 0;
        return self.token(.owner, oi, owner.generation);
    }
    fn release(self: *Store, h: *?Handle) !void {
        const owner = try self.ownerSlot(h.* orelse return error.AlreadyReleased);
        if (owner.borrows != 0) return error.OutstandingBorrow;
        const p = self.object(owner);
        // Invalidate the individual owner before dropping its reference. A
        // copied/stale token cannot decrement the object again, even with
        // another independently retained owner still live.
        if (p.header == 1) self.objects[owner.object.?].pointer = null;
        owner.object = null;
        owner.object_generation = 0;
        h.* = null;
        p.vtable.rel.?(p);
    }
    fn borrow(self: *Store, h: Handle) !Handle {
        const owner = try self.ownerSlot(h);
        _ = self.object(owner);
        const idx: u32 = blk: {
            for (self.borrows, 0..) |slot, i| if (slot.owner == null) break :blk @intCast(i);
            return error.Capacity;
        };
        const generation = try self.issue();
        const slot = &self.borrows[idx];
        slot.generation = generation;
        slot.owner = h.slot;
        slot.owner_generation = h.generation;
        owner.borrows += 1;
        return self.token(.borrow, idx, slot.generation);
    }
    fn borrowSlot(self: *Store, h: Handle) !*BorrowSlot {
        try self.live();
        if (h.domain != self.domain) return error.ForeignDomain;
        if (h.kind != .borrow) return error.WrongHandleKind;
        if (h.slot >= self.borrows.len) return error.InvalidHandle;
        const slot = &self.borrows[h.slot];
        if (slot.generation != h.generation or slot.owner == null) return error.StaleHandle;
        return slot;
    }
    fn borrowedOwner(self: *Store, slot: *const BorrowSlot) !*OwnerSlot {
        return self.ownerSlot(self.token(.owner, slot.owner.?, slot.owner_generation));
    }
    fn closeBorrow(self: *Store, h: *?Handle) !void {
        const slot = try self.borrowSlot(h.* orelse return error.AlreadyReleased);
        const owner = try self.borrowedOwner(slot);
        if (owner.borrows == 0) @panic("borrow accounting invariant");
        owner.borrows -= 1;
        slot.owner = null;
        slot.owner_generation = 0;
        h.* = null;
    }
    fn read(self: *Store, h: Handle) !u32 {
        return self.object(try self.ownerSlot(h)).payload;
    }
    fn write(self: *Store, h: Handle, value: u32) !void {
        self.object(try self.ownerSlot(h)).payload = value;
    }
    fn readBorrow(self: *Store, h: Handle) !u32 {
        return self.object(try self.borrowedOwner(try self.borrowSlot(h))).payload;
    }
    fn writeBorrow(self: *Store, h: Handle, value: u32) !void {
        self.object(try self.borrowedOwner(try self.borrowSlot(h))).payload = value;
    }
    fn refs(self: *Store, h: Handle) !u64 {
        return self.object(try self.ownerSlot(h)).header;
    }
    fn close(self: *Store) !void {
        try self.live();
        for (self.owners) |slot| if (slot.object != null) return error.LiveOwnership;
        for (self.borrows) |slot| if (slot.owner != null) return error.LiveOwnership;
        for (self.objects) |slot| if (slot.pointer != null) return error.LiveOwnership;
        self.closed = true;
    }
};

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
    const f = finalized;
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
    try require(finalized - f == 1);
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
    try require(finalized - f == 4);
}

fn capacityChecks(store: *Store) !void {
    const before = counters();
    const f = finalized;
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
    try require(finalized - f == 1);
}

pub fn main(_: std.process.Init) !void {
    try require(std.mem.eql(u8, std.mem.span(rt_gc_name()), "rc"));
    const start = counters();
    try require(start.live == 0 and start.allocated == 0 and start.freed == 0);
    var store = try Store.init();
    const before = counters();
    const f = finalized;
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
    try require(finalized - f == 104);
    std.debug.print("managed fixture: {d} stock-equivalent checksums, 104 real RC alloc/free, 104 finalizations, live=0 (PASS)\n", .{checks});
    try ownershipChecks(&store);
    try capacityChecks(&store);
    try store.close();
    rt_gc_collect();
    var stats: kx.Stats = undefined;
    rt_gc_stats(&stats);
    const end = counters();
    try require(end.allocated == 109 and end.freed == 109 and end.live == 0 and end.pauses == 0 and finalized == 109 and stats.collections == 0 and stats.reclaimed == 0);
    std.debug.print("ZGC rc managed-only: actual alloc={d} free={d} finalizations={d} live={d}; retain/borrow/stale/foreign/capacity/cleanup gates PASS\n", .{ end.allocated, end.freed, finalized, end.live });
}
