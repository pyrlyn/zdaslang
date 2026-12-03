//! Private bounded RC store, shared only by opt-in managed probes.
const std = @import("std");
const kx = @import("kxgc");
extern fn rt_rc_try_alloc(size: i64) ?*anyopaque;
extern fn rt_free(pointer: ?*anyopaque, size: i64) void;
pub const Counters = extern struct { allocated: i64, freed: i64, live: i64, pauses: i64 };
extern fn zdas_zgc_counters(out: *Counters) void;
pub fn counters() Counters {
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
pub fn finalizations() u64 {
    return finalized;
}
pub const allocation_size = @sizeOf(Pod);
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

pub const Kind = enum { owner, borrow };
pub const Handle = struct { domain: u64, slot: u32, generation: u64, kind: Kind };
const ObjectSlot = struct { generation: u64 = 0, pointer: ?*Pod = null };
const OwnerSlot = struct { generation: u64 = 0, object: ?u32 = null, object_generation: u64 = 0, borrows: u32 = 0 };
const BorrowSlot = struct { generation: u64 = 0, owner: ?u32 = null, owner_generation: u64 = 0 };
const max_gen = std.math.maxInt(u64);
var next_domain: u64 = 1;
pub const Store = struct {
    domain: u64,
    closed: bool = false,
    next_token_generation: u64 = 1,
    objects: [8]ObjectSlot = @splat(.{}),
    owners: [16]OwnerSlot = @splat(.{}),
    borrows: [16]BorrowSlot = @splat(.{}),

    pub fn init() !Store {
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
    pub fn allocate(self: *Store, value: u32) !Handle {
        try self.live();
        const oi = try self.freeOwner();
        const obj_idx: u32 = blk: {
            for (self.objects, 0..) |slot, i| if (slot.pointer == null and slot.generation != max_gen) break :blk @intCast(i);
            return error.Capacity;
        };
        // Do not publish even a token generation until real RC allocation succeeds.
        if (self.next_token_generation == max_gen) return error.GenerationExhausted;
        const generation = self.next_token_generation;
        const p: *Pod = @ptrCast(@alignCast(rt_rc_try_alloc(@sizeOf(Pod)) orelse return error.AllocFailed));
        self.next_token_generation += 1;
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
    pub fn retain(self: *Store, h: Handle) !Handle {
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
    pub fn release(self: *Store, h: *?Handle) !void {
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
    pub fn borrow(self: *Store, h: Handle) !Handle {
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
    pub fn closeBorrow(self: *Store, h: *?Handle) !void {
        const slot = try self.borrowSlot(h.* orelse return error.AlreadyReleased);
        const owner = try self.borrowedOwner(slot);
        if (owner.borrows == 0) @panic("borrow accounting invariant");
        owner.borrows -= 1;
        slot.owner = null;
        slot.owner_generation = 0;
        h.* = null;
    }
    pub fn read(self: *Store, h: Handle) !u32 {
        return self.object(try self.ownerSlot(h)).payload;
    }
    pub fn write(self: *Store, h: Handle, value: u32) !void {
        self.object(try self.ownerSlot(h)).payload = value;
    }
    pub fn readBorrow(self: *Store, h: Handle) !u32 {
        return self.object(try self.borrowedOwner(try self.borrowSlot(h))).payload;
    }
    pub fn writeBorrow(self: *Store, h: Handle, value: u32) !void {
        self.object(try self.borrowedOwner(try self.borrowSlot(h))).payload = value;
    }
    pub fn refs(self: *Store, h: Handle) !u64 {
        return self.object(try self.ownerSlot(h)).header;
    }
    pub fn close(self: *Store) !void {
        try self.live();
        for (self.owners) |slot| if (slot.object != null) return error.LiveOwnership;
        for (self.borrows) |slot| if (slot.owner != null) return error.LiveOwnership;
        for (self.objects) |slot| if (slot.pointer != null) return error.LiveOwnership;
        self.closed = true;
    }
};
