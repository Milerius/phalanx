//! Multi-threaded Phalanx-Zig benchmark using a persistent pthread worker pool.
//! Prints CSV: `bench_name,best_ns,checksum`.

const std = @import("std");
const c = std.c;
const px = @import("phalanx.zig");

const Pos = extern struct { x: f32, y: f32, z: f32, pad: f32 };
const Vel = extern struct { vx: f32, vy: f32, vz: f32, pad: f32 };
const Health = extern struct { hp: i32, max_hp: i32 };
const Tag0 = extern struct { d: u8 };
const Tag1 = extern struct { d: u8 };
const Tag2 = extern struct { d: u8 };
const Tag3 = extern struct { d: u8 };

const CID_POS: px.ComponentId = 0;
const CID_VEL: px.ComponentId = 1;
const CID_HEALTH: px.ComponentId = 2;
const CID_TAG0: px.ComponentId = 4;
const CID_TAG1: px.ComponentId = 5;
const CID_TAG2: px.ComponentId = 6;
const CID_TAG3: px.ComponentId = 7;

const REPS: usize = 5;
const MAX_WORKERS: usize = 32;

const BenchRes = struct { ns: i64, chk: i64 };

fn nowNs() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

const JobFn = *const fn (*anyopaque, usize, usize) void;

const WorkerArg = struct {
    pool: *ParPool,
    tid: usize,
};

const ParPool = struct {
    nthreads: usize = 1,
    threads: [MAX_WORKERS]c.pthread_t = undefined,
    args: [MAX_WORKERS]WorkerArg = undefined,
    func: ?JobFn = null,
    ctx: ?*anyopaque = null,
    epoch: std.atomic.Value(u64) align(128) = std.atomic.Value(u64).init(0),
    done_count: std.atomic.Value(usize) align(128) = std.atomic.Value(usize).init(0),
    stop: std.atomic.Value(bool) align(128) = std.atomic.Value(bool).init(false),

    fn workerEntry(raw: ?*anyopaque) callconv(.c) ?*anyopaque {
        const arg: *WorkerArg = @ptrCast(@alignCast(raw.?));
        const p = arg.pool;
        const tid = arg.tid;
        var seen: u64 = 0;
        while (true) {
            var cur = p.epoch.load(.acquire);
            while (cur == seen) {
                if (p.stop.load(.monotonic)) return null;
                std.atomic.spinLoopHint();
                cur = p.epoch.load(.acquire);
            }
            seen = cur;
            p.func.?(p.ctx.?, tid, p.nthreads);
            _ = p.done_count.fetchAdd(1, .release);
        }
    }

    fn init(self: *ParPool, nthreads: usize) void {
        self.nthreads = @min(@max(nthreads, 1), MAX_WORKERS);
        self.epoch = std.atomic.Value(u64).init(0);
        self.done_count = std.atomic.Value(usize).init(0);
        self.stop = std.atomic.Value(bool).init(false);
        for (1..self.nthreads) |t| {
            self.args[t] = .{ .pool = self, .tid = t };
            _ = c.pthread_create(&self.threads[t], null, workerEntry, &self.args[t]);
        }
    }

    fn dispatch(self: *ParPool, func: JobFn, ctx: *anyopaque) void {
        self.func = func;
        self.ctx = ctx;
        self.done_count.store(0, .monotonic);
        _ = self.epoch.fetchAdd(1, .release);
        func(ctx, 0, self.nthreads);
        const want = self.nthreads - 1;
        while (self.done_count.load(.acquire) < want) {
            std.atomic.spinLoopHint();
        }
    }

    fn deinit(self: *ParPool) void {
        self.stop.store(true, .release);
        for (1..self.nthreads) |t| {
            _ = c.pthread_join(self.threads[t], null);
        }
    }
};

inline fn kernelIter2(noalias p: [*]Pos, noalias v: [*]const Vel, lo: usize, hi: usize) void {
    for (lo..hi) |i| {
        p[i].x += v[i].vx;
        p[i].y += v[i].vy;
        p[i].z += v[i].vz;
    }
}

inline fn kernelCompute(noalias p: [*]Pos, noalias v: [*]const Vel, noalias h: [*]Health, lo: usize, hi: usize, comptime rounds: usize) void {
    for (lo..hi) |i| {
        p[i].x += v[i].vx;
        p[i].y += v[i].vy;
        p[i].z += v[i].vz;
        var s: u32 = @bitCast(h[i].hp);
        for (0..rounds) |_| {
            s = (s *% 1664525 +% 1013904223) ^ (s >> 13);
        }
        h[i].hp = @bitCast(s & 0x00FF_FFFF);
    }
}

const Iter2Job = struct { p: [*]Pos, v: [*]const Vel, n: usize, next: std.atomic.Value(usize) align(128) = std.atomic.Value(usize).init(0) };
fn runIter2Job(raw: *anyopaque, _: usize, _: usize) void {
    const j: *Iter2Job = @ptrCast(@alignCast(raw));
    const chunk: usize = 16384;
    while (true) {
        const lo = j.next.fetchAdd(chunk, .monotonic);
        if (lo >= j.n) break;
        const hi = @min(lo + chunk, j.n);
        kernelIter2(j.p, j.v, lo, hi);
    }
}

const ComputeJob = struct { p: [*]Pos, v: [*]const Vel, h: [*]Health, n: usize, next: std.atomic.Value(usize) align(128) = std.atomic.Value(usize).init(0) };
fn runComputeJob(raw: *anyopaque, _: usize, _: usize) void {
    const j: *ComputeJob = @ptrCast(@alignCast(raw));
    const chunk: usize = 2048;
    while (true) {
        const lo = j.next.fetchAdd(chunk, .monotonic);
        if (lo >= j.n) break;
        const hi = @min(lo + chunk, j.n);
        kernelCompute(j.p, j.v, j.h, lo, hi, 64);
    }
}

const FragJob = struct { w: *px.World, q: *px.QueryPlan, next: std.atomic.Value(usize) align(128) = std.atomic.Value(usize).init(0) };
fn runFragJob(raw: *anyopaque, _: usize, _: usize) void {
    const j: *FragJob = @ptrCast(@alignCast(raw));
    const m = j.q.matches.len;
    const ms = j.q.matches.data.?;
    const ts = j.w.tables.data.?;
    while (true) {
        const mi = j.next.fetchAdd(1, .monotonic);
        if (mi >= m) break;
        const mt = ms[mi];
        const tbl = &ts[mt.table_id];
        const p: [*]Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
        const v: [*]const Vel = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?);
        const h: [*]Health = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[2])].buf.data.?);
        kernelCompute(p, v, h, 0, tbl.len, 16);
    }
}

fn benchParIter2(pool: *ParPool) BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        _ = w.spawnBatch2(1_000_000, Pos, CID_POS, .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
            Vel, CID_VEL, .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 });
        var q = px.QueryPlan.init2(CID_POS, CID_VEL);
        defer q.deinit();
        q.sync(&w);
        const mt = q.matches.data.?[0];
        const tbl = &w.tables.data.?[mt.table_id];
        var job = Iter2Job{
            .p = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?),
            .v = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?),
            .n = tbl.len,
        };
        const t0 = nowNs();
        for (0..20) |_| {
            job.next.store(0, .monotonic);
            pool.dispatch(runIter2Job, &job);
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        var sum: f64 = 0.0;
        for (0..tbl.len) |i| sum += @as(f64, job.p[i].x) + @as(f64, job.p[i].y) + @as(f64, job.p[i].z);
        chk = @intFromFloat(sum * 4.0);
    }
    return .{ .ns = best, .chk = chk };
}

fn benchParCompute(pool: *ParPool) BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        w.registerType(Health, CID_HEALTH);
        _ = w.spawnBatch3(200_000, Pos, CID_POS, .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
            Vel, CID_VEL, .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
            Health, CID_HEALTH, .{ .hp = 100, .max_hp = 100 });
        var q = px.QueryPlan.init3(CID_POS, CID_VEL, CID_HEALTH);
        defer q.deinit();
        q.sync(&w);
        const mt = q.matches.data.?[0];
        const tbl = &w.tables.data.?[mt.table_id];
        var job = ComputeJob{
            .p = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?),
            .v = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?),
            .h = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[2])].buf.data.?),
            .n = tbl.len,
        };
        const t0 = nowNs();
        for (0..20) |_| {
            job.next.store(0, .monotonic);
            pool.dispatch(runComputeJob, &job);
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        var sum_hp: i64 = 0;
        var sum_pos: f64 = 0.0;
        for (0..tbl.len) |i| {
            sum_hp += job.h[i].hp;
            sum_pos += @as(f64, job.p[i].x) + @as(f64, job.p[i].y) + @as(f64, job.p[i].z);
        }
        chk = sum_hp + @as(i64, @intFromFloat(sum_pos * 4.0));
    }
    return .{ .ns = best, .chk = chk };
}

fn benchParFrag16(pool: *ParPool) BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        w.registerType(Health, CID_HEALTH);
        w.registerType(Tag0, CID_TAG0);
        w.registerType(Tag1, CID_TAG1);
        w.registerType(Tag2, CID_TAG2);
        w.registerType(Tag3, CID_TAG3);
        for (0..16) |combo| {
            var m = px.ComponentMask.single(CID_POS).withBit(CID_VEL).withBit(CID_HEALTH);
            if ((combo & 1) != 0) m = m.withBit(CID_TAG0);
            if ((combo & 2) != 0) m = m.withBit(CID_TAG1);
            if ((combo & 4) != 0) m = m.withBit(CID_TAG2);
            if ((combo & 8) != 0) m = m.withBit(CID_TAG3);
            const tid = w.getOrCreateTable(m);
            const tbl = &w.tables.data.?[tid];
            const sr = tbl.pushRowsUninit(31_250);
            w.entities.reserveFreshSlots(31_250, tid, @intCast(sr), tbl.entities.data.? + sr);
            const cp = tbl.colPtr(Pos, CID_POS).?;
            const cv = tbl.colPtr(Vel, CID_VEL).?;
            const ch = tbl.colPtr(Health, CID_HEALTH).?;
            for (0..31_250) |i| {
                cp[sr + i] = .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 };
                cv[sr + i] = .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 };
                ch[sr + i] = .{ .hp = 100, .max_hp = 100 };
            }
        }
        var q = px.QueryPlan.init3(CID_POS, CID_VEL, CID_HEALTH);
        defer q.deinit();
        q.sync(&w);
        var job = FragJob{ .w = &w, .q = &q };
        const t0 = nowNs();
        for (0..20) |_| {
            job.next.store(0, .monotonic);
            pool.dispatch(runFragJob, &job);
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        var sum_hp: i64 = 0;
        var sum_pos: f64 = 0.0;
        const ms = q.matches.data.?;
        const ts = w.tables.data.?;
        for (0..q.matches.len) |mi| {
            const mt = ms[mi];
            const tbl = &ts[mt.table_id];
            const p: [*]const Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
            const h: [*]const Health = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[2])].buf.data.?);
            for (0..tbl.len) |i| {
                sum_hp += h[i].hp;
                sum_pos += @as(f64, p[i].x) + @as(f64, p[i].y) + @as(f64, p[i].z);
            }
        }
        chk = sum_hp + @as(i64, @intFromFloat(sum_pos * 4.0));
    }
    return .{ .ns = best, .chk = chk };
}

fn emitRow(name: [*:0]const u8, r: BenchRes) void {
    _ = c.printf("%s,%lld,%lld\n", name, @as(c_longlong, @intCast(r.ns)), @as(c_longlong, @intCast(r.chk)));
}

pub fn main() void {
    const ncpu: usize = @intCast(std.Thread.getCpuCount() catch 8);
    var pool = ParPool{};
    pool.init(ncpu);
    defer pool.deinit();
    emitRow("par_iter2_1m_x20", benchParIter2(&pool));
    emitRow("par_compute_200k_x20", benchParCompute(&pool));
    emitRow("par_frag16_500k_x20", benchParFrag16(&pool));
}
