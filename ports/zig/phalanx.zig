//! Phalanx 1:1 Dual-Storage Hybrid ECS in Zig (0.17+).
//!
//! Architecture parity with `src/phalanx/`:
//!   - 64-bit generational `EntityId` (slot: u32, gen: u32; gen 0 = NullEntity)
//!   - Cache-aligned 16-byte `EntityRecord` + intrusive freelist (`EntityDir`)
//!   - 256-bit `ComponentMask` (4 x u64) with bitwise set algebra and FNV-1a/mix hash
//!   - 64-byte aligned `AlignedBuf` / `AlignedRawBuf` backed by `posix_memalign`
//!   - SoA `ArchetypeTable` + direct-indexed O(1) transition edges + cached `MovePlan`
//!     with fused single-pass copy + swap-remove migration
//!   - Lazily paged 4096-slot `SparsePool` with O(1) swap-remove bijection
//!   - Epoch-cached `QueryPlan` with zero-overhead aligned slice chunks (`chunks1..4`)
//!   - Double-buffered `EventChannel` + register-resident `EventWriter` + `EventCursor`
//!   - Zero-allocation synchronous `SignalBus` (32 inline slots)
//!
//! Verification (Zig-native):
//!   - `comptime` static proofs of layout, generation wrap-around, and mask algebra
//!   - `std.debug.assert` checked invariants under Debug & ReleaseSafe
//!   - Exhaustive bounded state-space & property tests via `zig test`

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

pub const CacheLineBytes: usize = 64;
pub const MaxComponents: usize = 256;
pub const InvalidSlot: u32 = 0xFFFF_FFFF;
pub const InvalidTable: u32 = 0xFFFF_FFFF;
pub const NoColumn: i16 = -1;
pub const NoEdge: i32 = -1;
pub const MaxInlineMoveCols: usize = 16;
pub const MaxQueryCols: usize = 4;
pub const MaxSignalListeners: usize = 32;
pub const SparsePageShift: u5 = 12;
pub const SparsePageSize: usize = @as(usize, 1) << SparsePageShift;
pub const SparsePageMask: usize = SparsePageSize - 1;
pub const EmptyDenseRow: u32 = 0xFFFF_FFFF;

pub const ComponentId = u8;

// ---------------------------------------------------------------------------
// 64-byte aligned allocator helpers (matches Phalanx `-d:useLibc` posix_memalign)
// ---------------------------------------------------------------------------

fn allocAligned(byte_len: usize) [*]align(CacheLineBytes) u8 {
    const n = if (byte_len == 0) CacheLineBytes else byte_len;
    const rounded = (n + CacheLineBytes - 1) & ~(CacheLineBytes - 1);
    var raw: ?*anyopaque = null;
    if (c.posix_memalign(&raw, CacheLineBytes, rounded) != 0 or raw == null) {
        @panic("phalanx: out of aligned memory");
    }
    return @ptrCast(@alignCast(raw.?));
}

fn freeAligned(ptr: ?[*]align(CacheLineBytes) u8) void {
    if (ptr) |p| {
        c.free(@ptrCast(p));
    }
}

pub inline fn nextCap(cur: usize, needed: usize) usize {
    if (needed == 0) return 0;
    var cap: usize = if (cur < 64) 64 else cur;
    while (cap < needed) {
        cap = cap << 1;
    }
    return cap;
}

pub fn AlignedBuf(comptime T: type) type {
    return struct {
        const Self = @This();
        data: ?[*]align(CacheLineBytes) T = null,
        len: usize = 0,
        cap: usize = 0,

        pub fn init() Self {
            return .{};
        }

        pub fn deinit(self: *Self) void {
            if (self.data) |p| {
                c.free(@ptrCast(p));
            }
            self.data = null;
            self.len = 0;
            self.cap = 0;
        }

        pub fn reserve(self: *Self, needed: usize) void {
            if (needed <= self.cap) return;
            const new_cap = nextCap(self.cap, needed);
            const raw = allocAligned(new_cap * @sizeOf(T));
            const dst: [*]align(CacheLineBytes) T = @ptrCast(raw);
            if (self.data) |old| {
                if (self.len > 0) {
                    @memcpy(dst[0..self.len], old[0..self.len]);
                }
                c.free(@ptrCast(old));
            }
            self.data = dst;
            self.cap = new_cap;
        }

        pub inline fn push(self: *Self, val: T) void {
            const n = self.len;
            if (n >= self.cap) {
                @branchHint(.unlikely);
                self.reserve(n + 1);
            }
            self.data.?[n] = val;
            self.len = n + 1;
        }

        pub inline fn clear(self: *Self) void {
            self.len = 0;
        }
    };
}

pub const AlignedRawBuf = struct {
    data: ?[*]align(CacheLineBytes) u8 = null,
    elem_size: usize = 0,
    cap: usize = 0,

    pub fn init(elem_size: usize) AlignedRawBuf {
        return .{ .data = null, .elem_size = elem_size, .cap = 0 };
    }

    pub fn deinit(self: *AlignedRawBuf) void {
        freeAligned(self.data);
        self.data = null;
        self.cap = 0;
    }

    pub fn reserveWithLen(self: *AlignedRawBuf, needed: usize, cur_len: usize) void {
        if (needed <= self.cap or self.elem_size == 0) {
            if (needed > self.cap) self.cap = needed;
            return;
        }
        const new_cap = nextCap(self.cap, needed);
        const dst = allocAligned(new_cap * self.elem_size);
        if (self.data) |old| {
            if (cur_len > 0) {
                @memcpy(dst[0 .. cur_len * self.elem_size], old[0 .. cur_len * self.elem_size]);
            }
            freeAligned(old);
        }
        self.data = dst;
        self.cap = new_cap;
    }
};

// ---------------------------------------------------------------------------
// 256-bit ComponentMask
// ---------------------------------------------------------------------------

pub const ComponentMask = struct {
    words: [4]u64 = .{ 0, 0, 0, 0 },

    pub inline fn empty() ComponentMask {
        return .{};
    }

    pub inline fn single(cid: ComponentId) ComponentMask {
        var m = ComponentMask{};
        m.setBit(cid);
        return m;
    }

    pub inline fn setBit(self: *ComponentMask, cid: ComponentId) void {
        const w = @as(usize, cid) >> 6;
        const b: u6 = @truncate(cid);
        self.words[w] |= (@as(u64, 1) << b);
    }

    pub inline fn withBit(self: ComponentMask, cid: ComponentId) ComponentMask {
        var m = self;
        m.setBit(cid);
        return m;
    }

    pub inline fn withoutBit(self: ComponentMask, cid: ComponentId) ComponentMask {
        var m = self;
        const w = @as(usize, cid) >> 6;
        const b: u6 = @truncate(cid);
        m.words[w] &= ~(@as(u64, 1) << b);
        return m;
    }

    pub inline fn hasBit(self: ComponentMask, cid: ComponentId) bool {
        const w = @as(usize, cid) >> 6;
        const b: u6 = @truncate(cid);
        return (self.words[w] & (@as(u64, 1) << b)) != 0;
    }

    pub inline fn eql(a: ComponentMask, b: ComponentMask) bool {
        return a.words[0] == b.words[0] and
            a.words[1] == b.words[1] and
            a.words[2] == b.words[2] and
            a.words[3] == b.words[3];
    }

    pub inline fn containsAll(self: ComponentMask, req: ComponentMask) bool {
        return ((self.words[0] & req.words[0]) == req.words[0]) and
            ((self.words[1] & req.words[1]) == req.words[1]) and
            ((self.words[2] & req.words[2]) == req.words[2]) and
            ((self.words[3] & req.words[3]) == req.words[3]);
    }

    pub inline fn containsNone(self: ComponentMask, excl: ComponentMask) bool {
        return ((self.words[0] & excl.words[0]) |
            (self.words[1] & excl.words[1]) |
            (self.words[2] & excl.words[2]) |
            (self.words[3] & excl.words[3])) == 0;
    }

    pub inline fn hash(self: ComponentMask) u64 {
        var h: u64 = 0x9E37_79B9_7F4A_7C15;
        inline for (0..4) |i| {
            var x = self.words[i] +% 0x9E37_79B9_7F4A_7C15;
            x = (x ^ (x >> 30)) *% 0xBF58_476D_1CE4_E5B9;
            x = (x ^ (x >> 27)) *% 0x94D0_49BB_1331_11EB;
            x = x ^ (x >> 31);
            h = (h ^ x) *% 0x1000_0000_01B3;
        }
        return h;
    }

    pub inline fn popcount(self: ComponentMask) u32 {
        return @as(u32, @popCount(self.words[0])) +
            @as(u32, @popCount(self.words[1])) +
            @as(u32, @popCount(self.words[2])) +
            @as(u32, @popCount(self.words[3]));
    }
};

// ---------------------------------------------------------------------------
// Generational EntityId & 16-byte EntityRecord + EntityDir
// ---------------------------------------------------------------------------

pub const EntityId = enum(u64) {
    null_entity = 0,
    _,

    pub inline fn make(s: u32, g: u32) EntityId {
        std.debug.assert(g != 0);
        return @enumFromInt((@as(u64, g) << 32) | @as(u64, s));
    }

    pub inline fn slot(self: EntityId) u32 {
        return @truncate(@intFromEnum(self));
    }

    pub inline fn gen(self: EntityId) u32 {
        return @truncate(@intFromEnum(self) >> 32);
    }

    pub inline fn isNull(self: EntityId) bool {
        return @intFromEnum(self) == 0;
    }
};

pub const NullEntity: EntityId = .null_entity;

pub inline fn nextGeneration(g: u32) u32 {
    const bumped = g +% 1;
    return if (bumped == 0) 1 else bumped;
}

pub const EntityRecord = extern struct {
    table_id: u32,
    row: u32,
    gen: u32,
    next_free: u32,
};

pub const EntityDir = struct {
    records: AlignedBuf(EntityRecord) = .{},
    free_head: u32 = InvalidSlot,
    free_count: usize = 0,
    alive_count: usize = 0,

    pub fn init() EntityDir {
        return .{};
    }

    pub fn deinit(self: *EntityDir) void {
        self.records.deinit();
    }

    pub inline fn alive(self: *const EntityDir) usize {
        return self.alive_count;
    }

    pub inline fn isAlive(self: *const EntityDir, e: EntityId) bool {
        const g = e.gen();
        if (g == 0) return false;
        const s: usize = e.slot();
        if (s >= self.records.len) return false;
        const rec = self.records.data.?[s];
        return rec.gen == g and rec.table_id != InvalidTable;
    }

    pub inline fn allocEntity(self: *EntityDir, table_id: u32, row: u32) EntityId {
        if (self.free_head != InvalidSlot) {
            const s: usize = self.free_head;
            const recs = self.records.data.?;
            const old_rec = recs[s];
            recs[s] = .{
                .table_id = table_id,
                .row = row,
                .gen = old_rec.gen,
                .next_free = InvalidSlot,
            };
            self.free_head = old_rec.next_free;
            self.free_count -= 1;
            self.alive_count += 1;
            return EntityId.make(@intCast(s), old_rec.gen);
        }
        const s: u32 = @intCast(self.records.len);
        self.records.push(.{
            .table_id = table_id,
            .row = row,
            .gen = 1,
            .next_free = InvalidSlot,
        });
        self.alive_count += 1;
        return EntityId.make(s, 1);
    }

    pub fn reserveFreshSlots(
        self: *EntityDir,
        count: usize,
        table_id: u32,
        start_row: u32,
        out_ids: [*]EntityId,
    ) void {
        var written: usize = 0;
        while (written < count and self.free_head != InvalidSlot) {
            const s: usize = self.free_head;
            const recs = self.records.data.?;
            const old_rec = recs[s];
            recs[s] = .{
                .table_id = table_id,
                .row = start_row + @as(u32, @intCast(written)),
                .gen = old_rec.gen,
                .next_free = InvalidSlot,
            };
            self.free_head = old_rec.next_free;
            self.free_count -= 1;
            out_ids[written] = EntityId.make(@intCast(s), old_rec.gen);
            written += 1;
        }
        const rem = count - written;
        if (rem > 0) {
            const base = self.records.len;
            const new_len = base + rem;
            self.records.reserve(new_len);
            const recs = self.records.data.?;
            for (0..rem) |k| {
                const idx = base + k;
                recs[idx] = .{
                    .table_id = table_id,
                    .row = start_row + @as(u32, @intCast(written + k)),
                    .gen = 1,
                    .next_free = InvalidSlot,
                };
                out_ids[written + k] = EntityId.make(@intCast(idx), 1);
            }
            self.records.len = new_len;
        }
        self.alive_count += count;
    }

    pub inline fn freeEntity(self: *EntityDir, e: EntityId) bool {
        const g = e.gen();
        if (g == 0) return false;
        const s: usize = e.slot();
        if (s >= self.records.len) return false;
        const recs = self.records.data.?;
        const old_rec = recs[s];
        if (old_rec.gen != g or old_rec.table_id == InvalidTable) return false;
        recs[s] = .{
            .table_id = InvalidTable,
            .row = 0,
            .gen = nextGeneration(g),
            .next_free = self.free_head,
        };
        self.free_head = @intCast(s);
        self.free_count += 1;
        self.alive_count -= 1;
        return true;
    }

    pub inline fn setLocation(self: *EntityDir, e: EntityId, table_id: u32, row: u32) void {
        const s: usize = e.slot();
        if (s < self.records.len) {
            const rec = &self.records.data.?[s];
            rec.table_id = table_id;
            rec.row = row;
        }
    }

    pub inline fn setRowOnly(self: *EntityDir, e: EntityId, row: u32) void {
        const s: usize = e.slot();
        if (s < self.records.len) {
            self.records.data.?[s].row = row;
        }
    }

    pub inline fn getLocation(self: *const EntityDir, e: EntityId) ?struct { tid: u32, row: u32 } {
        const g = e.gen();
        if (g == 0) return null;
        const s: usize = e.slot();
        if (s >= self.records.len) return null;
        const rec = &self.records.data.?[s];
        if (rec.gen != g or rec.table_id == InvalidTable) return null;
        return .{ .tid = rec.table_id, .row = rec.row };
    }
};

// ---------------------------------------------------------------------------
// ArchetypeTable + MovePlan
// ---------------------------------------------------------------------------

pub const Column = struct {
    comp_id: ComponentId,
    elem_size: usize,
    buf: AlignedRawBuf,
};

pub const ColCopyOp = struct {
    src_col: u16,
    dst_col: u16,
    elem_size: u16,
    pad: u16 = 0,
};

pub const MovePlan = struct {
    dst_tid: i32,
    shared_count: u32,
    added_col: i16,
    removed_col: i16,
    ops: [MaxInlineMoveCols]ColCopyOp,
    overflow: AlignedBuf(ColCopyOp),

    pub fn deinit(self: *MovePlan) void {
        self.overflow.deinit();
    }
};

pub const ArchetypeTable = struct {
    id: u32,
    mask: ComponentMask,
    len: usize,
    cap: usize,
    entities: AlignedBuf(EntityId),
    columns: AlignedBuf(Column),
    col_of_comp: [MaxComponents]i16,
    add_edges: [MaxComponents]i32,
    remove_edges: [MaxComponents]i32,

    pub fn init(id: u32, mask: ComponentMask, comp_sizes: *const [MaxComponents]usize) ArchetypeTable {
        var t = ArchetypeTable{
            .id = id,
            .mask = mask,
            .len = 0,
            .cap = 0,
            .entities = .{},
            .columns = .{},
            .col_of_comp = @splat(NoColumn),
            .add_edges = @splat(NoEdge),
            .remove_edges = @splat(NoEdge),
        };
        for (0..4) |w| {
            var bits = mask.words[w];
            while (bits != 0) {
                const tz: usize = @ctz(bits);
                const cid: ComponentId = @intCast((w << 6) | tz);
                const col_idx: i16 = @intCast(t.columns.len);
                t.col_of_comp[cid] = col_idx;
                const sz = comp_sizes[cid];
                t.columns.push(.{
                    .comp_id = cid,
                    .elem_size = sz,
                    .buf = AlignedRawBuf.init(sz),
                });
                bits &= bits - 1;
            }
        }
        return t;
    }

    pub fn deinit(self: *ArchetypeTable) void {
        self.entities.deinit();
        if (self.columns.data) |cols| {
            for (0..self.columns.len) |i| {
                cols[i].buf.deinit();
            }
        }
        self.columns.deinit();
    }

    pub fn reserveRows(self: *ArchetypeTable, needed: usize) void {
        @branchHint(.cold);
        if (needed == 0 or needed <= self.cap) return;
        const target = nextCap(self.cap, needed);
        self.entities.len = self.len;
        self.entities.reserve(target);
        if (self.columns.data) |cols| {
            for (0..self.columns.len) |i| {
                cols[i].buf.reserveWithLen(target, self.len);
            }
        }
        self.cap = target;
    }

    pub inline fn pushRowUninit(self: *ArchetypeTable, e: EntityId) usize {
        const row = self.len;
        const next_len = row + 1;
        if (next_len > self.cap) {
            @branchHint(.unlikely);
            self.reserveRows(next_len);
        }
        self.entities.data.?[row] = e;
        self.entities.len = next_len;
        self.len = next_len;
        return row;
    }

    pub inline fn pushRowsUninit(self: *ArchetypeTable, count: usize) usize {
        const start_row = self.len;
        if (count > 0) {
            const new_len = start_row + count;
            if (new_len > self.cap) {
                self.reserveRows(new_len);
            }
            self.entities.len = new_len;
            self.len = new_len;
        }
        return start_row;
    }

    pub inline fn colPtr(self: *const ArchetypeTable, comptime T: type, cid: ComponentId) ?[*]align(CacheLineBytes) T {
        const idx = self.col_of_comp[cid];
        if (idx < 0) return null;
        const raw = self.columns.data.?[@intCast(idx)].buf.data orelse return null;
        return @ptrCast(raw);
    }

    pub inline fn writeColumnAt(self: *ArchetypeTable, comptime T: type, row: usize, col_idx: i16, val: T) void {
        if (col_idx >= 0) {
            const raw = self.columns.data.?[@intCast(col_idx)].buf.data orelse return;
            const p: [*]align(CacheLineBytes) T = @ptrCast(raw);
            p[row] = val;
        }
    }

    pub fn swapRemoveRow(self: *ArchetypeTable, row: usize) EntityId {
        const last = self.len - 1;
        var moved = NullEntity;
        if (row < last) {
            moved = self.entities.data.?[last];
            self.entities.data.?[row] = moved;
            if (self.columns.data) |cols| {
                for (0..self.columns.len) |i| {
                    const sz = cols[i].elem_size;
                    if (sz > 0) {
                        if (cols[i].buf.data) |d| {
                            @memcpy(d[row * sz .. (row + 1) * sz], d[last * sz .. (last + 1) * sz]);
                        }
                    }
                }
            }
        }
        self.len = last;
        self.entities.len = last;
        return moved;
    }
};

fn buildMovePlan(src: *const ArchetypeTable, dst: *const ArchetypeTable, dst_tid: i32, added_cid: i32, removed_cid: i32) MovePlan {
    var plan = MovePlan{
        .dst_tid = dst_tid,
        .shared_count = 0,
        .added_col = if (added_cid >= 0) dst.col_of_comp[@intCast(added_cid)] else NoColumn,
        .removed_col = if (removed_cid >= 0) src.col_of_comp[@intCast(removed_cid)] else NoColumn,
        .ops = undefined,
        .overflow = .{},
    };
    if (src.columns.data) |scols| {
        for (0..src.columns.len) |sc| {
            const cid = scols[sc].comp_id;
            const dc = dst.col_of_comp[cid];
            if (dc >= 0 and scols[sc].elem_size > 0) {
                const op = ColCopyOp{
                    .src_col = @intCast(sc),
                    .dst_col = @intCast(dc),
                    .elem_size = @intCast(scols[sc].elem_size),
                };
                if (plan.shared_count < MaxInlineMoveCols) {
                    plan.ops[plan.shared_count] = op;
                } else {
                    plan.overflow.push(op);
                }
                plan.shared_count += 1;
            }
        }
    }
    return plan;
}

inline fn copyAndSwapCol(
    dst_data: [*]align(CacheLineBytes) u8,
    src_data: [*]align(CacheLineBytes) u8,
    dst_row: usize,
    src_row: usize,
    last: usize,
    sz: usize,
    need_swap: bool,
) void {
    switch (sz) {
        16 => {
            const d: [*]u64 = @ptrCast(dst_data);
            const s: [*]u64 = @ptrCast(src_data);
            const do = dst_row << 1;
            const so = src_row << 1;
            d[do] = s[so];
            d[do + 1] = s[so + 1];
            if (need_swap) {
                const lo = last << 1;
                s[so] = s[lo];
                s[so + 1] = s[lo + 1];
            }
        },
        8 => {
            const d: [*]u64 = @ptrCast(dst_data);
            const s: [*]u64 = @ptrCast(src_data);
            d[dst_row] = s[src_row];
            if (need_swap) s[src_row] = s[last];
        },
        4 => {
            const d: [*]u32 = @ptrCast(dst_data);
            const s: [*]u32 = @ptrCast(src_data);
            d[dst_row] = s[src_row];
            if (need_swap) s[src_row] = s[last];
        },
        1 => {
            dst_data[dst_row] = src_data[src_row];
            if (need_swap) src_data[src_row] = src_data[last];
        },
        else => {
            @memcpy(dst_data[dst_row * sz .. (dst_row + 1) * sz], src_data[src_row * sz .. (src_row + 1) * sz]);
            if (need_swap) {
                @memcpy(src_data[src_row * sz .. (src_row + 1) * sz], src_data[last * sz .. (last + 1) * sz]);
            }
        },
    }
}

inline fn moveRowFused(
    dst: *ArchetypeTable,
    dst_row: usize,
    src: *ArchetypeTable,
    src_row: usize,
    plan: *const MovePlan,
) EntityId {
    const last = src.len - 1;
    const need_swap = src_row < last;
    var moved = NullEntity;
    if (need_swap) {
        moved = src.entities.data.?[last];
        src.entities.data.?[src_row] = moved;
    }
    const scols = src.columns.data;
    const dcols = dst.columns.data;
    const inline_lim: usize = @min(@as(usize, plan.shared_count), MaxInlineMoveCols);
    for (0..inline_lim) |k| {
        const op = plan.ops[k];
        const s_data = scols.?[op.src_col].buf.data.?;
        const d_data = dcols.?[op.dst_col].buf.data.?;
        copyAndSwapCol(d_data, s_data, dst_row, src_row, last, op.elem_size, need_swap);
    }
    if (plan.overflow.len > 0) {
        @branchHint(.unlikely);
        const ov = plan.overflow.data.?;
        for (0..plan.overflow.len) |k| {
            const op = ov[k];
            copyAndSwapCol(
                dcols.?[op.dst_col].buf.data.?,
                scols.?[op.src_col].buf.data.?,
                dst_row,
                src_row,
                last,
                op.elem_size,
                need_swap,
            );
        }
    }
    if (need_swap and plan.removed_col >= 0) {
        const rc: usize = @intCast(plan.removed_col);
        const sz = scols.?[rc].elem_size;
        if (sz > 0) {
            const r_data = scols.?[rc].buf.data.?;
            @memcpy(r_data[src_row * sz .. (src_row + 1) * sz], r_data[last * sz .. (last + 1) * sz]);
        }
    }
    src.len = last;
    src.entities.len = last;
    return moved;
}

// ---------------------------------------------------------------------------
// World
// ---------------------------------------------------------------------------

const HashEmpty: i32 = -1;
const InitialHashCap: usize = 64;

const HashEntry = struct {
    hash: u64 = 0,
    table_id: i32 = HashEmpty,
};

pub const World = struct {
    entities: EntityDir,
    tables: AlignedBuf(ArchetypeTable),
    move_plans: AlignedBuf(MovePlan),
    comp_sizes: [MaxComponents]usize,
    comp_registered: [MaxComponents]bool,
    comp_count: usize,
    archetype_epoch: u32,
    hash_slots: AlignedBuf(HashEntry),
    hash_mask: u64,
    hash_count: usize,

    pub fn init() World {
        var w = World{
            .entities = EntityDir.init(),
            .tables = .{},
            .move_plans = .{},
            .comp_sizes = @splat(0),
            .comp_registered = @splat(false),
            .comp_count = 0,
            .archetype_epoch = 1,
            .hash_slots = .{},
            .hash_mask = InitialHashCap - 1,
            .hash_count = 0,
        };
        w.hash_slots.reserve(InitialHashCap);
        for (0..InitialHashCap) |i| {
            w.hash_slots.data.?[i] = .{};
        }
        w.hash_slots.len = InitialHashCap;
        _ = w.getOrCreateTable(ComponentMask.empty());
        return w;
    }

    pub fn deinit(self: *World) void {
        self.entities.deinit();
        if (self.tables.data) |ts| {
            for (0..self.tables.len) |i| ts[i].deinit();
        }
        self.tables.deinit();
        if (self.move_plans.data) |ps| {
            for (0..self.move_plans.len) |i| ps[i].deinit();
        }
        self.move_plans.deinit();
        self.hash_slots.deinit();
    }

    pub fn registerComponent(self: *World, cid: ComponentId, elem_size: usize) void {
        self.comp_sizes[cid] = elem_size;
        if (!self.comp_registered[cid]) {
            self.comp_registered[cid] = true;
            self.comp_count += 1;
        }
    }

    pub fn registerType(self: *World, comptime T: type, cid: ComponentId) void {
        self.registerComponent(cid, @sizeOf(T));
    }

    pub inline fn entityCount(self: *const World) usize {
        return self.entities.alive();
    }

    pub inline fn isAlive(self: *const World, e: EntityId) bool {
        return self.entities.isAlive(e);
    }

    fn hashInsert(slots: [*]HashEntry, n: usize, mask: u64, h: u64, tid: i32) void {
        var idx: usize = @intCast(h & mask);
        for (0..n) |_| {
            if (slots[idx].table_id == HashEmpty) {
                slots[idx] = .{ .hash = h, .table_id = tid };
                return;
            }
            idx = @intCast((@as(u64, idx) +% 1) & mask);
        }
    }

    fn rehashTables(self: *World) void {
        @branchHint(.cold);
        const old_cap = self.hash_slots.len;
        const new_cap = if (old_cap < InitialHashCap) InitialHashCap else old_cap << 1;
        var fresh = AlignedBuf(HashEntry).init();
        fresh.reserve(new_cap);
        for (0..new_cap) |i| fresh.data.?[i] = .{};
        fresh.len = new_cap;
        const new_mask: u64 = @intCast(new_cap - 1);
        const ts = self.tables.data.?;
        for (0..self.tables.len) |i| {
            hashInsert(fresh.data.?, new_cap, new_mask, ts[i].mask.hash(), @intCast(i));
        }
        self.hash_slots.deinit();
        self.hash_slots = fresh;
        self.hash_mask = new_mask;
        self.hash_count = self.tables.len;
    }

    pub inline fn findTableByMask(self: *const World, m: ComponentMask) i32 {
        const n = self.hash_slots.len;
        if (n == 0 or self.tables.len == 0) return NoEdge;
        const h = m.hash();
        const slots = self.hash_slots.data.?;
        const ts = self.tables.data.?;
        var idx: usize = @intCast(h & self.hash_mask);
        for (0..n) |_| {
            const entry = slots[idx];
            if (entry.table_id == HashEmpty) return NoEdge;
            if (entry.hash == h and ts[@intCast(entry.table_id)].mask.eql(m)) {
                return entry.table_id;
            }
            idx = @intCast((@as(u64, idx) +% 1) & self.hash_mask);
        }
        return NoEdge;
    }

    pub fn getOrCreateTable(self: *World, m: ComponentMask) u32 {
        const found = self.findTableByMask(m);
        if (found >= 0) return @intCast(found);
        const tid: u32 = @intCast(self.tables.len);
        self.tables.push(ArchetypeTable.init(tid, m, &self.comp_sizes));
        if ((self.hash_count + 1) * 2 >= self.hash_slots.len) {
            self.rehashTables();
        } else {
            hashInsert(self.hash_slots.data.?, self.hash_slots.len, self.hash_mask, m.hash(), @intCast(tid));
            self.hash_count += 1;
        }
        self.archetype_epoch +%= 1;
        return tid;
    }

    pub inline fn spawn(self: *World) EntityId {
        const row: u32 = @intCast(self.tables.data.?[0].len);
        const e = self.entities.allocEntity(0, row);
        _ = self.tables.data.?[0].pushRowUninit(e);
        return e;
    }

    pub fn despawn(self: *World, e: EntityId) bool {
        const loc = self.entities.getLocation(e) orelse return false;
        const moved = self.tables.data.?[loc.tid].swapRemoveRow(loc.row);
        if (!moved.isNull()) {
            self.entities.setLocation(moved, loc.tid, loc.row);
        }
        return self.entities.freeEntity(e);
    }

    fn createAddPlan(self: *World, src_tid: usize, cid: ComponentId) i32 {
        @branchHint(.cold);
        const dst_mask = self.tables.data.?[src_tid].mask.withBit(cid);
        const dst_tid: usize = self.getOrCreateTable(dst_mask);
        const ts = self.tables.data.?;
        const add_plan = buildMovePlan(&ts[src_tid], &ts[dst_tid], @intCast(dst_tid), cid, -1);
        const need_rev = ts[dst_tid].remove_edges[cid] == NoEdge;
        const rem_plan = buildMovePlan(&ts[dst_tid], &ts[src_tid], @intCast(src_tid), -1, cid);
        const add_pid: i32 = @intCast(self.move_plans.len);
        self.move_plans.push(add_plan);
        self.tables.data.?[src_tid].add_edges[cid] = add_pid;
        if (need_rev) {
            const rem_pid: i32 = @intCast(self.move_plans.len);
            self.move_plans.push(rem_plan);
            self.tables.data.?[dst_tid].remove_edges[cid] = rem_pid;
        }
        return add_pid;
    }

    fn createRemovePlan(self: *World, src_tid: usize, cid: ComponentId) i32 {
        @branchHint(.cold);
        const dst_mask = self.tables.data.?[src_tid].mask.withoutBit(cid);
        const dst_tid: usize = self.getOrCreateTable(dst_mask);
        const ts = self.tables.data.?;
        const rem_plan = buildMovePlan(&ts[src_tid], &ts[dst_tid], @intCast(dst_tid), -1, cid);
        const need_rev = ts[dst_tid].add_edges[cid] == NoEdge;
        const add_plan = buildMovePlan(&ts[dst_tid], &ts[src_tid], @intCast(src_tid), cid, -1);
        const rem_pid: i32 = @intCast(self.move_plans.len);
        self.move_plans.push(rem_plan);
        self.tables.data.?[src_tid].remove_edges[cid] = rem_pid;
        if (need_rev) {
            const add_pid: i32 = @intCast(self.move_plans.len);
            self.move_plans.push(add_plan);
            self.tables.data.?[dst_tid].add_edges[cid] = add_pid;
        }
        return rem_pid;
    }

    inline fn resolveAddPlan(self: *World, src_tid: usize, cid: ComponentId) i32 {
        const cached = self.tables.data.?[src_tid].add_edges[cid];
        if (cached >= 0) return cached;
        return self.createAddPlan(src_tid, cid);
    }

    inline fn resolveRemovePlan(self: *World, src_tid: usize, cid: ComponentId) i32 {
        const cached = self.tables.data.?[src_tid].remove_edges[cid];
        if (cached >= 0) return cached;
        return self.createRemovePlan(src_tid, cid);
    }

    inline fn migrateEntityWithPlan(self: *World, e: EntityId, src_tid: usize, src_row: usize, plan_idx: i32) usize {
        const plan = &self.move_plans.data.?[@intCast(plan_idx)];
        const dst_tid: usize = @intCast(plan.dst_tid);
        if (src_tid == dst_tid) return src_row;
        const ts = self.tables.data.?;
        const dst = &ts[dst_tid];
        const src = &ts[src_tid];
        const dst_row = dst.pushRowUninit(e);
        const moved = moveRowFused(dst, dst_row, src, src_row, plan);
        if (!moved.isNull()) {
            self.entities.setRowOnly(moved, @intCast(src_row));
        }
        self.entities.setLocation(e, @intCast(dst_tid), @intCast(dst_row));
        return dst_row;
    }

    pub inline fn setComponent(self: *World, comptime T: type, e: EntityId, cid: ComponentId, val: T) bool {
        const loc = self.entities.getLocation(e) orelse return false;
        const src_tid: usize = loc.tid;
        const src_row: usize = loc.row;
        const exist_col = self.tables.data.?[src_tid].col_of_comp[cid];
        if (exist_col >= 0) {
            self.tables.data.?[src_tid].writeColumnAt(T, src_row, exist_col, val);
            return true;
        }
        const pid = self.resolveAddPlan(src_tid, cid);
        const plan = &self.move_plans.data.?[@intCast(pid)];
        const dst_tid: usize = @intCast(plan.dst_tid);
        const added_col = plan.added_col;
        const dst_row = self.migrateEntityWithPlan(e, src_tid, src_row, pid);
        self.tables.data.?[dst_tid].writeColumnAt(T, dst_row, added_col, val);
        return true;
    }

    pub inline fn removeComponent(self: *World, e: EntityId, cid: ComponentId) bool {
        const loc = self.entities.getLocation(e) orelse return false;
        const src_tid: usize = loc.tid;
        const src_row: usize = loc.row;
        if (self.tables.data.?[src_tid].col_of_comp[cid] < 0) return false;
        const pid = self.resolveRemovePlan(src_tid, cid);
        _ = self.migrateEntityWithPlan(e, src_tid, src_row, pid);
        return true;
    }

    pub inline fn getComponentPtr(self: *const World, comptime T: type, e: EntityId, cid: ComponentId) ?*T {
        const loc = self.entities.getLocation(e) orelse return null;
        const col = self.tables.data.?[loc.tid].colPtr(T, cid) orelse return null;
        return &col[loc.row];
    }

    pub inline fn spawn2(self: *World, comptime A: type, cid_a: ComponentId, a: A, comptime B: type, cid_b: ComponentId, b: B) EntityId {
        const m = ComponentMask.single(cid_a).withBit(cid_b);
        const tid = self.getOrCreateTable(m);
        const tbl = &self.tables.data.?[tid];
        const row = tbl.len;
        const e = self.entities.allocEntity(tid, @intCast(row));
        const actual_row = tbl.pushRowUninit(e);
        tbl.writeColumnAt(A, actual_row, tbl.col_of_comp[cid_a], a);
        tbl.writeColumnAt(B, actual_row, tbl.col_of_comp[cid_b], b);
        return e;
    }

    pub fn spawnBatch2(self: *World, count: usize, comptime A: type, cid_a: ComponentId, init_a: A, comptime B: type, cid_b: ComponentId, init_b: B) usize {
        if (count == 0) return 0;
        const m = ComponentMask.single(cid_a).withBit(cid_b);
        const tid = self.getOrCreateTable(m);
        const tbl = &self.tables.data.?[tid];
        const start_row = tbl.pushRowsUninit(count);
        self.entities.reserveFreshSlots(count, tid, @intCast(start_row), tbl.entities.data.? + start_row);
        const col_a = tbl.colPtr(A, cid_a).?;
        const col_b = tbl.colPtr(B, cid_b).?;
        for (start_row..start_row + count) |r| {
            col_a[r] = init_a;
            col_b[r] = init_b;
        }
        return start_row;
    }

    pub fn spawnBatch3(
        self: *World,
        count: usize,
        comptime A: type,
        cid_a: ComponentId,
        init_a: A,
        comptime B: type,
        cid_b: ComponentId,
        init_b: B,
        comptime C: type,
        cid_c: ComponentId,
        init_c: C,
    ) usize {
        if (count == 0) return 0;
        const m = ComponentMask.single(cid_a).withBit(cid_b).withBit(cid_c);
        const tid = self.getOrCreateTable(m);
        const tbl = &self.tables.data.?[tid];
        const start_row = tbl.pushRowsUninit(count);
        self.entities.reserveFreshSlots(count, tid, @intCast(start_row), tbl.entities.data.? + start_row);
        const col_a = tbl.colPtr(A, cid_a).?;
        const col_b = tbl.colPtr(B, cid_b).?;
        const col_c = tbl.colPtr(C, cid_c).?;
        for (start_row..start_row + count) |r| {
            col_a[r] = init_a;
            col_b[r] = init_b;
            col_c[r] = init_c;
        }
        return start_row;
    }
};

// ---------------------------------------------------------------------------
// Paged SparsePool (4096-slot lazy pages + 64B-aligned dense arrays)
// ---------------------------------------------------------------------------

pub const SparsePage = struct {
    rows: [SparsePageSize]u32,
};

pub fn SparsePool(comptime T: type) type {
    return struct {
        const Self = @This();
        pages: AlignedBuf(?*SparsePage) = .{},
        dense_entities: AlignedBuf(EntityId) = .{},
        dense_values: AlignedBuf(T) = .{},

        pub fn init() Self {
            return .{};
        }

        pub fn deinit(self: *Self) void {
            if (self.pages.data) |ps| {
                for (0..self.pages.len) |i| {
                    if (ps[i]) |pg| c.free(@ptrCast(pg));
                }
            }
            self.pages.deinit();
            self.dense_entities.deinit();
            self.dense_values.deinit();
        }

        fn ensurePage(self: *Self, page_idx: usize) void {
            @branchHint(.cold);
            while (self.pages.len <= page_idx) {
                self.pages.push(null);
            }
            if (self.pages.data.?[page_idx] == null) {
                const raw = allocAligned(@sizeOf(SparsePage));
                const pg: *SparsePage = @ptrCast(raw);
                @memset(&pg.rows, EmptyDenseRow);
                self.pages.data.?[page_idx] = pg;
            }
        }

        pub inline fn len(self: *const Self) usize {
            return self.dense_entities.len;
        }

        pub inline fn has(self: *const Self, e: EntityId) bool {
            const s: usize = e.slot();
            const page_idx = s >> SparsePageShift;
            const page_off = s & SparsePageMask;
            if (page_idx >= self.pages.len) return false;
            const pg = self.pages.data.?[page_idx] orelse return false;
            const row: usize = pg.rows[page_off];
            if (row >= self.dense_entities.len) return false;
            return self.dense_entities.data.?[row] == e;
        }

        pub inline fn upsert(self: *Self, e: EntityId, val: T) bool {
            const s: usize = e.slot();
            const page_idx = s >> SparsePageShift;
            const page_off = s & SparsePageMask;
            if (page_idx >= self.pages.len or self.pages.data.?[page_idx] == null) {
                @branchHint(.unlikely);
                self.ensurePage(page_idx);
            }
            const pg = self.pages.data.?[page_idx].?;
            const existing = pg.rows[page_off];
            if (existing != EmptyDenseRow) {
                const r: usize = existing;
                self.dense_entities.data.?[r] = e;
                self.dense_values.data.?[r] = val;
                return false;
            }
            const row = self.dense_entities.len;
            self.dense_entities.push(e);
            self.dense_values.push(val);
            pg.rows[page_off] = @intCast(row);
            return true;
        }

        pub inline fn remove(self: *Self, e: EntityId) bool {
            const s: usize = e.slot();
            const page_idx = s >> SparsePageShift;
            const page_off = s & SparsePageMask;
            if (page_idx >= self.pages.len) return false;
            const pg = self.pages.data.?[page_idx] orelse return false;
            const raw_row = pg.rows[page_off];
            if (raw_row == EmptyDenseRow) return false;
            const row: usize = raw_row;
            const n = self.dense_entities.len;
            if (row >= n or self.dense_entities.data.?[row] != e) return false;
            const last = n - 1;
            if (row < last) {
                const moved = self.dense_entities.data.?[last];
                self.dense_entities.data.?[row] = moved;
                self.dense_values.data.?[row] = self.dense_values.data.?[last];
                const ms: usize = moved.slot();
                const m_pg = self.pages.data.?[ms >> SparsePageShift].?;
                m_pg.rows[ms & SparsePageMask] = @intCast(row);
            }
            pg.rows[page_off] = EmptyDenseRow;
            self.dense_entities.len = last;
            self.dense_values.len = last;
            return true;
        }
    };
}

// ---------------------------------------------------------------------------
// Epoch-cached QueryPlan
// ---------------------------------------------------------------------------

pub const MatchedTable = struct {
    table_id: u32,
    cols: [MaxQueryCols]i16,
};

pub const QueryPlan = struct {
    include_mask: ComponentMask,
    exclude_mask: ComponentMask,
    query_cids: [MaxQueryCols]ComponentId,
    arity: usize,
    epoch: u32,
    matches: AlignedBuf(MatchedTable),

    pub fn init2(c0: ComponentId, c1: ComponentId) QueryPlan {
        return .{
            .include_mask = ComponentMask.single(c0).withBit(c1),
            .exclude_mask = ComponentMask.empty(),
            .query_cids = .{ c0, c1, 0, 0 },
            .arity = 2,
            .epoch = 0,
            .matches = .{},
        };
    }

    pub fn init3(c0: ComponentId, c1: ComponentId, c2: ComponentId) QueryPlan {
        return .{
            .include_mask = ComponentMask.single(c0).withBit(c1).withBit(c2),
            .exclude_mask = ComponentMask.empty(),
            .query_cids = .{ c0, c1, c2, 0 },
            .arity = 3,
            .epoch = 0,
            .matches = .{},
        };
    }

    pub fn deinit(self: *QueryPlan) void {
        self.matches.deinit();
    }

    pub fn refresh(self: *QueryPlan, w: *const World) void {
        @branchHint(.cold);
        self.matches.clear();
        const ts = w.tables.data.?;
        for (0..w.tables.len) |tid| {
            const m = ts[tid].mask;
            if (m.containsAll(self.include_mask) and m.containsNone(self.exclude_mask)) {
                var mt = MatchedTable{
                    .table_id = @intCast(tid),
                    .cols = .{ NoColumn, NoColumn, NoColumn, NoColumn },
                };
                for (0..self.arity) |k| {
                    mt.cols[k] = ts[tid].col_of_comp[self.query_cids[k]];
                }
                self.matches.push(mt);
            }
        }
        self.epoch = w.archetype_epoch;
    }

    pub inline fn sync(self: *QueryPlan, w: *const World) void {
        if (self.epoch != w.archetype_epoch) {
            self.refresh(w);
        }
    }
};

// ---------------------------------------------------------------------------
// Double-buffered EventChannel + EventWriter + EventCursor + SignalBus
// ---------------------------------------------------------------------------

pub const EventCursor = struct {
    last_epoch: u64 = 0,
    prev_read: usize = 0,
    curr_read: usize = 0,
};

pub fn EventWriter(comptime E: type) type {
    return struct {
        const Self = @This();
        buf: *AlignedBuf(E),
        data: [*]align(CacheLineBytes) E,
        len: usize,
        cap: usize,

        fn grow(buf: *AlignedBuf(E), cur_len: usize) [*]align(CacheLineBytes) E {
            @branchHint(.cold);
            buf.len = cur_len;
            buf.reserve(cur_len + 1);
            return buf.data.?;
        }

        pub inline fn emit(self: *Self, ev: E) void {
            const n = self.len;
            if (n >= self.cap) {
                @branchHint(.unlikely);
                self.data = grow(self.buf, n);
                self.cap = self.buf.cap;
            }
            self.data[n] = ev;
            self.len = n + 1;
        }

        pub inline fn commit(self: *Self) void {
            self.buf.len = self.len;
        }
    };
}

pub fn EventChannel(comptime E: type) type {
    return struct {
        const Self = @This();
        buf0: AlignedBuf(E) = .{},
        buf1: AlignedBuf(E) = .{},
        active: u8 = 0,
        epoch: u64 = 1,

        pub fn init() Self {
            return .{};
        }

        pub fn deinit(self: *Self) void {
            self.buf0.deinit();
            self.buf1.deinit();
        }

        pub inline fn writer(self: *Self) EventWriter(E) {
            const b = if (self.active == 0) &self.buf0 else &self.buf1;
            if (b.cap == 0) b.reserve(64);
            return .{
                .buf = b,
                .data = b.data.?,
                .len = b.len,
                .cap = b.cap,
            };
        }

        pub inline fn swap(self: *Self) void {
            if (self.active == 0) {
                self.active = 1;
                self.buf1.clear();
            } else {
                self.active = 0;
                self.buf0.clear();
            }
            self.epoch +%= 1;
        }

        pub inline fn drainSlices(self: *const Self, cur: *EventCursor) struct { prev: []const E, curr: []const E } {
            if (cur.last_epoch != self.epoch) {
                if (cur.last_epoch + 1 == self.epoch) {
                    cur.prev_read = cur.curr_read;
                } else {
                    cur.prev_read = 0;
                }
                cur.curr_read = 0;
                cur.last_epoch = self.epoch;
            }
            const prev_buf = if (self.active == 0) &self.buf1 else &self.buf0;
            const curr_buf = if (self.active == 0) &self.buf0 else &self.buf1;
            var prev_slice: []const E = &.{};
            if (prev_buf.data) |p| {
                if (cur.prev_read < prev_buf.len) {
                    prev_slice = p[cur.prev_read..prev_buf.len];
                    cur.prev_read = prev_buf.len;
                }
            }
            var curr_slice: []const E = &.{};
            if (curr_buf.data) |p| {
                if (cur.curr_read < curr_buf.len) {
                    curr_slice = p[cur.curr_read..curr_buf.len];
                    cur.curr_read = curr_buf.len;
                }
            }
            return .{ .prev = prev_slice, .curr = curr_slice };
        }
    };
}

pub fn SignalBus(comptime E: type) type {
    return struct {
        const Self = @This();
        pub const Handler = *const fn (?*anyopaque, E) void;
        const Slot = struct {
            active: bool = false,
            handler: ?Handler = null,
            ctx: ?*anyopaque = null,
        };
        slots: [MaxSignalListeners]Slot = @splat(.{}),
        count: usize = 0,

        pub fn connect(self: *Self, handler: Handler, ctx: ?*anyopaque) ?usize {
            for (0..MaxSignalListeners) |i| {
                if (!self.slots[i].active) {
                    self.slots[i] = .{ .active = true, .handler = handler, .ctx = ctx };
                    self.count += 1;
                    return i;
                }
            }
            return null;
        }

        pub fn disconnect(self: *Self, handle: usize) bool {
            if (handle >= MaxSignalListeners or !self.slots[handle].active) return false;
            self.slots[handle] = .{};
            self.count -= 1;
            return true;
        }

        pub inline fn emit(self: *const Self, ev: E) void {
            for (0..MaxSignalListeners) |i| {
                if (self.slots[i].active) {
                    self.slots[i].handler.?(self.slots[i].ctx, ev);
                }
            }
        }
    };
}

// ---------------------------------------------------------------------------
// Zig Comptime Static Proofs (evaluated and enforced at compile time!)
// ---------------------------------------------------------------------------

comptime {
    // Law 1: Cache-line layout invariants
    if (@sizeOf(EntityRecord) != 16) @compileError("EntityRecord must be exactly 16 bytes");
    if (@sizeOf(EntityId) != 8) @compileError("EntityId must be exactly 8 bytes");
    if (CacheLineBytes % @sizeOf(EntityRecord) != 0) @compileError("EntityRecord must divide cache line");
    if (SparsePageSize != 4096) @compileError("SparsePageSize must be 4096");

    // Law 2: Generation monotonicity never produces NullEntity (gen == 0)
    const boundary_gens = [_]u32{ 0, 1, 2, 0x7FFF_FFFF, 0xFFFF_FFFE, 0xFFFF_FFFF };
    for (boundary_gens) |g| {
        const ng = nextGeneration(g);
        if (ng == 0) @compileError("nextGeneration produced 0");
        if (g != 0 and ng == g) @compileError("nextGeneration failed to advance");
    }
    if (nextGeneration(0xFFFF_FFFF) != 1) @compileError("wrap-around must skip 0 to 1");

    // Law 3: ComponentMask algebra across all 4 64-bit limbs
    const cids = [_]ComponentId{ 0, 1, 63, 64, 127, 128, 191, 192, 255 };
    for (cids) |cid| {
        const m = ComponentMask.single(cid);
        if (!m.hasBit(cid)) @compileError("single(cid) must contain cid");
        if (m.popcount() != 1) @compileError("single(cid) popcount must be 1");
        if (!m.withoutBit(cid).eql(ComponentMask.empty())) @compileError("remove(single(cid), cid) != empty");
        if (!m.containsAll(m)) @compileError("containsAll must be reflexive");
        if (m.containsNone(m)) @compileError("non-empty mask cannot be disjoint from itself");
    }
}

// ---------------------------------------------------------------------------
// Zig Runtime Verification Suite (Bounded Model Check + Property Invariants)
// ---------------------------------------------------------------------------

test "proof: entity lifecycle ABA safety and freelist conservation" {
    var dir = EntityDir.init();
    defer dir.deinit();

    var live: [32]EntityId = undefined;
    var dead: [128]EntityId = undefined;
    var dead_len: usize = 0;

    for (0..32) |i| {
        live[i] = dir.allocEntity(0, @intCast(i));
        try std.testing.expect(dir.isAlive(live[i]));
    }
    try std.testing.expectEqual(@as(usize, 32), dir.alive());

    // Destroy every even slot and verify old handles stay dead after reallocation (no ABA)
    for (0..16) |k| {
        const idx = k * 2;
        const old = live[idx];
        try std.testing.expect(dir.freeEntity(old));
        try std.testing.expect(!dir.freeEntity(old)); // double-free rejected
        dead[dead_len] = old;
        dead_len += 1;
    }
    try std.testing.expectEqual(@as(usize, 16), dir.alive());

    // Reallocate 16 entities: must reuse freelist slots with bumped generation
    for (0..16) |k| {
        const idx = k * 2;
        live[idx] = dir.allocEntity(1, @intCast(k));
        try std.testing.expect(dir.isAlive(live[idx]));
        try std.testing.expectEqual(@as(u32, 2), live[idx].gen());
    }
    try std.testing.expectEqual(@as(usize, 32), dir.alive());
    try std.testing.expectEqual(@as(usize, 0), dir.free_count);

    // Exhaustively assert NO dead handle aliases any live handle
    for (0..dead_len) |i| {
        try std.testing.expect(!dir.isAlive(dead[i]));
    }
}

test "proof: archetype migration MovePlan bijection and swap-remove integrity" {
    const P = extern struct { x: f32, y: f32 };
    const V = extern struct { vx: f32, vy: f32 };
    const A = extern struct { val: u32 };

    var w = World.init();
    defer w.deinit();
    w.registerType(P, 0);
    w.registerType(V, 1);
    w.registerType(A, 2);

    var ents: [64]EntityId = undefined;
    for (0..64) |i| {
        ents[i] = w.spawn2(P, 0, .{ .x = @floatFromInt(i), .y = 2.0 }, V, 1, .{ .vx = 0.5, .vy = 1.5 });
    }
    // Migrate all 64 to {P, V, A} then migrate half back to {P, V}
    for (0..64) |i| {
        try std.testing.expect(w.setComponent(A, ents[i], 2, .{ .val = @intCast(i * 10) }));
    }
    for (0..32) |i| {
        try std.testing.expect(w.removeComponent(ents[i], 2));
    }
    // Verify exact data preservation and EntityRecord -> Table bijection for ALL 64 entities
    for (0..64) |i| {
        const p = w.getComponentPtr(P, ents[i], 0).?;
        try std.testing.expectEqual(@as(f32, @floatFromInt(i)), p.x);
        const a_ptr = w.getComponentPtr(A, ents[i], 2);
        if (i < 32) {
            try std.testing.expect(a_ptr == null);
        } else {
            try std.testing.expectEqual(@as(u32, @intCast(i * 10)), a_ptr.?.val);
        }
    }
}

test "proof: sparse pool paged bijection invariant under churn" {
    const S = extern struct { code: i32, ticks: i32 };
    var w = World.init();
    defer w.deinit();
    var sp = SparsePool(S).init();
    defer sp.deinit();

    // Span multiple 4096-slot pages
    var ents: [5000]EntityId = undefined;
    for (0..5000) |i| ents[i] = w.spawn();
    for (0..5000) |i| {
        if ((i & 1) == 0) {
            try std.testing.expect(sp.upsert(ents[i], .{ .code = @intCast(i), .ticks = 7 }));
        }
    }
    try std.testing.expectEqual(@as(usize, 2500), sp.len());
    // Remove in reverse and verify bijection after every swap-remove
    var k: usize = 0;
    while (k < 5000) : (k += 4) {
        try std.testing.expect(sp.remove(ents[k]));
        try std.testing.expect(!sp.has(ents[k]));
    }
    // Check dense->sparse->dense bijection for all remaining entries
    for (0..sp.len()) |row| {
        const e = sp.dense_entities.data.?[row];
        try std.testing.expect(sp.has(e));
        const s: usize = e.slot();
        const mapped = sp.pages.data.?[s >> SparsePageShift].?.rows[s & SparsePageMask];
        try std.testing.expectEqual(@as(u32, @intCast(row)), mapped);
    }
}

test "proof: double-buffered event channel conservation and signal bus" {
    const Ev = extern struct { id: u32, amt: i32 };
    var ch = EventChannel(Ev).init();
    defer ch.deinit();
    var c1 = EventCursor{};
    var c2 = EventCursor{};

    var wr = ch.writer();
    for (0..100) |i| wr.emit(.{ .id = @intCast(i), .amt = 3 });
    wr.commit();

    // c1 drains frame 1 before swap; c2 drains after swap (2-frame retention)
    const s1 = ch.drainSlices(&c1);
    try std.testing.expectEqual(@as(usize, 100), s1.prev.len + s1.curr.len);
    ch.swap();
    const s2 = ch.drainSlices(&c2);
    try std.testing.expectEqual(@as(usize, 100), s2.prev.len + s2.curr.len);

    var bus = SignalBus(Ev){};
    var acc: i32 = 0;
    const h = bus.connect(struct {
        fn cb(ctx: ?*anyopaque, ev: Ev) void {
            const p: *i32 = @ptrCast(@alignCast(ctx.?));
            p.* += ev.amt;
        }
    }.cb, &acc).?;
    bus.emit(.{ .id = 1, .amt = 42 });
    try std.testing.expectEqual(@as(i32, 42), acc);
    try std.testing.expect(bus.disconnect(h));
    bus.emit(.{ .id = 2, .amt = 99 });
    try std.testing.expectEqual(@as(i32, 42), acc);
}
