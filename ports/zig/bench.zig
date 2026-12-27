//! Exact 1:1 7-benchmark suite for Phalanx-Zig matching `benchmarks/phalanx_bench.nim`.
//! Prints CSV: `bench_name,best_ns,checksum`.

const std = @import("std");
const c = std.c;
const px = @import("phalanx.zig");

const Pos = extern struct { x: f32, y: f32, z: f32, pad: f32 };
const Vel = extern struct { vx: f32, vy: f32, vz: f32, pad: f32 };
const Health = extern struct { hp: i32, max_hp: i32 };
const Armor = extern struct { val: u32 };
const Status = extern struct { code: i32, ticks: i32 };
const Tag0 = extern struct { d: u8 };
const Tag1 = extern struct { d: u8 };
const Tag2 = extern struct { d: u8 };
const Tag3 = extern struct { d: u8 };
const DamageEvent = extern struct { src: u32, amount: i32 };

const CID_POS: px.ComponentId = 0;
const CID_VEL: px.ComponentId = 1;
const CID_HEALTH: px.ComponentId = 2;
const CID_ARMOR: px.ComponentId = 3;
const CID_TAG0: px.ComponentId = 4;
const CID_TAG1: px.ComponentId = 5;
const CID_TAG2: px.ComponentId = 6;
const CID_TAG3: px.ComponentId = 7;

const REPS: usize = 5;

const BenchRes = struct { ns: i64, chk: i64 };

fn nowNs() i64 {
    var ts: c.timespec = undefined;
    _ = c.clock_gettime(c.CLOCK.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
}

inline fn stepIter2(noalias p: [*]align(px.CacheLineBytes) Pos, noalias v: [*]align(px.CacheLineBytes) const Vel, n: usize) void {
    for (0..n) |i| {
        p[i].x += v[i].vx;
        p[i].y += v[i].vy;
        p[i].z += v[i].vz;
    }
}

inline fn stepIter3(noalias p: [*]align(px.CacheLineBytes) Pos, noalias v: [*]align(px.CacheLineBytes) const Vel, noalias h: [*]align(px.CacheLineBytes) Health, n: usize) void {
    for (0..n) |i| {
        p[i].x += v[i].vx;
        p[i].y += v[i].vy;
        p[i].z += v[i].vz;
        h[i].hp += 1;
    }
}

fn benchSpawnBatch() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        const t0 = nowNs();
        var w = px.World.init();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        _ = w.spawnBatch2(
            100_000,
            Pos,
            CID_POS,
            .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
            Vel,
            CID_VEL,
            .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
        );
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        chk = @intCast(w.entityCount());
        w.deinit();
    }
    return .{ .ns = best, .chk = chk };
}

fn benchIter2() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        _ = w.spawnBatch2(
            100_000,
            Pos,
            CID_POS,
            .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
            Vel,
            CID_VEL,
            .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
        );
        var q = px.QueryPlan.init2(CID_POS, CID_VEL);
        defer q.deinit();
        q.sync(&w);

        const t0 = nowNs();
        for (0..50) |_| {
            q.sync(&w);
            const ms = q.matches.data.?;
            const ts = w.tables.data.?;
            for (0..q.matches.len) |mi| {
                const mt = ms[mi];
                const tbl = &ts[mt.table_id];
                const n = tbl.len;
                if (n == 0) continue;
                const p: [*]align(px.CacheLineBytes) Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
                const v: [*]align(px.CacheLineBytes) const Vel = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?);
                stepIter2(p, v, n);
            }
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;

        var sum: f64 = 0.0;
        const ms = q.matches.data.?;
        const ts = w.tables.data.?;
        for (0..q.matches.len) |mi| {
            const mt = ms[mi];
            const tbl = &ts[mt.table_id];
            const p: [*]align(px.CacheLineBytes) const Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
            for (0..tbl.len) |i| {
                sum += @as(f64, p[i].x) + @as(f64, p[i].y) + @as(f64, p[i].z);
            }
        }
        chk = @intFromFloat(sum * 4.0);
    }
    return .{ .ns = best, .chk = chk };
}

fn benchIter3() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        w.registerType(Health, CID_HEALTH);
        _ = w.spawnBatch3(
            100_000,
            Pos,
            CID_POS,
            .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
            Vel,
            CID_VEL,
            .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
            Health,
            CID_HEALTH,
            .{ .hp = 100, .max_hp = 100 },
        );
        var q = px.QueryPlan.init3(CID_POS, CID_VEL, CID_HEALTH);
        defer q.deinit();
        q.sync(&w);

        const t0 = nowNs();
        for (0..50) |_| {
            q.sync(&w);
            const ms = q.matches.data.?;
            const ts = w.tables.data.?;
            for (0..q.matches.len) |mi| {
                const mt = ms[mi];
                const tbl = &ts[mt.table_id];
                const n = tbl.len;
                if (n == 0) continue;
                const p: [*]align(px.CacheLineBytes) Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
                const v: [*]align(px.CacheLineBytes) const Vel = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?);
                const h: [*]align(px.CacheLineBytes) Health = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[2])].buf.data.?);
                stepIter3(p, v, h, n);
            }
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;

        var sum_hp: i64 = 0;
        const ms = q.matches.data.?;
        const ts = w.tables.data.?;
        for (0..q.matches.len) |mi| {
            const mt = ms[mi];
            const tbl = &ts[mt.table_id];
            const h: [*]align(px.CacheLineBytes) const Health = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[2])].buf.data.?);
            for (0..tbl.len) |i| {
                sum_hp += h[i].hp;
            }
        }
        chk = sum_hp;
    }
    return .{ .ns = best, .chk = chk };
}

fn benchIterFrag16() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        w.registerType(Tag0, CID_TAG0);
        w.registerType(Tag1, CID_TAG1);
        w.registerType(Tag2, CID_TAG2);
        w.registerType(Tag3, CID_TAG3);
        for (0..16) |combo| {
            for (0..6250) |_| {
                const e = w.spawn2(
                    Pos,
                    CID_POS,
                    .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
                    Vel,
                    CID_VEL,
                    .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
                );
                if ((combo & 1) != 0) _ = w.setComponent(Tag0, e, CID_TAG0, .{ .d = 1 });
                if ((combo & 2) != 0) _ = w.setComponent(Tag1, e, CID_TAG1, .{ .d = 1 });
                if ((combo & 4) != 0) _ = w.setComponent(Tag2, e, CID_TAG2, .{ .d = 1 });
                if ((combo & 8) != 0) _ = w.setComponent(Tag3, e, CID_TAG3, .{ .d = 1 });
            }
        }
        var q = px.QueryPlan.init2(CID_POS, CID_VEL);
        defer q.deinit();
        q.sync(&w);

        const t0 = nowNs();
        for (0..50) |_| {
            q.sync(&w);
            const ms = q.matches.data.?;
            const ts = w.tables.data.?;
            for (0..q.matches.len) |mi| {
                const mt = ms[mi];
                const tbl = &ts[mt.table_id];
                const n = tbl.len;
                if (n == 0) continue;
                const p: [*]align(px.CacheLineBytes) Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
                const v: [*]align(px.CacheLineBytes) const Vel = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[1])].buf.data.?);
                stepIter2(p, v, n);
            }
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;

        var sum: f64 = 0.0;
        const ms = q.matches.data.?;
        const ts = w.tables.data.?;
        for (0..q.matches.len) |mi| {
            const mt = ms[mi];
            const tbl = &ts[mt.table_id];
            const p: [*]align(px.CacheLineBytes) const Pos = @ptrCast(tbl.columns.data.?[@intCast(mt.cols[0])].buf.data.?);
            for (0..tbl.len) |i| {
                sum += @as(f64, p[i].x) + @as(f64, p[i].y) + @as(f64, p[i].z);
            }
        }
        chk = @intFromFloat(sum * 4.0);
    }
    return .{ .ns = best, .chk = chk };
}

fn benchSparseChurn() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        var ents = px.AlignedBuf(px.EntityId).init();
        defer ents.deinit();
        ents.reserve(50_000);
        for (0..50_000) |_| ents.push(w.spawn());
        var sp = px.SparsePool(Status).init();
        defer sp.deinit();

        const t0 = nowNs();
        const e_ptr = ents.data.?;
        for (0..50_000) |i| {
            _ = sp.upsert(e_ptr[i], .{ .code = @intCast(i & 7), .ticks = 10 });
        }
        var acc: i64 = 0;
        if (sp.dense_values.data) |vals| {
            for (0..sp.dense_values.len) |i| acc += vals[i].ticks;
        }
        for (0..50_000) |i| {
            _ = sp.remove(e_ptr[i]);
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        chk = acc + @as(i64, @intCast(sp.len()));
    }
    return .{ .ns = best, .chk = chk };
}

fn benchTableAddRemove() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var w = px.World.init();
        defer w.deinit();
        w.registerType(Pos, CID_POS);
        w.registerType(Vel, CID_VEL);
        w.registerType(Armor, CID_ARMOR);
        var ents = px.AlignedBuf(px.EntityId).init();
        defer ents.deinit();
        ents.reserve(20_000);
        for (0..20_000) |_| {
            ents.push(w.spawn2(
                Pos,
                CID_POS,
                .{ .x = 1.0, .y = 2.0, .z = 3.0, .pad = 0.0 },
                Vel,
                CID_VEL,
                .{ .vx = 0.25, .vy = 0.5, .vz = 0.75, .pad = 0.0 },
            ));
        }

        const t0 = nowNs();
        const e_ptr = ents.data.?;
        for (0..20_000) |i| {
            _ = w.setComponent(Armor, e_ptr[i], CID_ARMOR, .{ .val = @intCast(i) });
        }
        for (0..20_000) |i| {
            _ = w.removeComponent(e_ptr[i], CID_ARMOR);
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        chk = @intCast(w.entityCount());
    }
    return .{ .ns = best, .chk = chk };
}

fn benchEvents() BenchRes {
    var best: i64 = std.math.maxInt(i64);
    var chk: i64 = 0;
    for (0..REPS) |_| {
        var ch = px.EventChannel(DamageEvent).init();
        defer ch.deinit();
        var cur = px.EventCursor{};
        var sum: i64 = 0;

        const t0 = nowNs();
        for (0..10) |_| {
            var wr = ch.writer();
            for (0..100_000) |i| {
                wr.emit(.{ .src = @intCast(i), .amount = @intCast((i & 15) + 1) });
            }
            wr.commit();
            const sl = ch.drainSlices(&cur);
            for (sl.prev) |ev| sum += ev.amount;
            for (sl.curr) |ev| sum += ev.amount;
            ch.swap();
        }
        const dt = nowNs() - t0;
        if (dt < best) best = dt;
        chk = sum;
    }
    return .{ .ns = best, .chk = chk };
}

fn emitRow(name: [*:0]const u8, r: BenchRes) void {
    _ = c.printf("%s,%lld,%lld\n", name, @as(c_longlong, @intCast(r.ns)), @as(c_longlong, @intCast(r.chk)));
}

pub fn main() void {
    emitRow("spawn_batch_100k", benchSpawnBatch());
    emitRow("iter2_100k_x50", benchIter2());
    emitRow("iter3_100k_x50", benchIter3());
    emitRow("iter_frag16_100k_x50", benchIterFrag16());
    emitRow("churn_sparse_50k", benchSparseChurn());
    emitRow("add_remove_table_20k", benchTableAddRemove());
    emitRow("events_100k_x10", benchEvents());
}
