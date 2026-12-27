// Multi-threaded bevy_ecs 0.15 benchmark using Bevy's native `par_iter_mut`
// on `ComputeTaskPool` (all logical CPU cores).
// Prints CSV: `bench_name,best_ns,checksum`.

use bevy_ecs::prelude::*;
use bevy_ecs::batching::BatchingStrategy;
use std::time::Instant;

#[derive(Component, Clone, Copy)]
struct Pos { x: f32, y: f32, z: f32, _pad: f32 }

#[derive(Component, Clone, Copy)]
struct Vel { vx: f32, vy: f32, vz: f32, _pad: f32 }

#[derive(Component, Clone, Copy)]
struct Health { hp: i32, _max_hp: i32 }

#[derive(Component, Clone, Copy)] struct Tag0(u8);
#[derive(Component, Clone, Copy)] struct Tag1(u8);
#[derive(Component, Clone, Copy)] struct Tag2(u8);
#[derive(Component, Clone, Copy)] struct Tag3(u8);

const REPS: usize = 5;

fn bench_par_iter2() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        world.spawn_batch((0..1_000_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
        )));
        let mut sched = Schedule::default();
        sched.add_systems(|mut q: Query<(&mut Pos, &Vel)>| {
            q.par_iter_mut()
                .batching_strategy(BatchingStrategy::fixed(16_384))
                .for_each(|(mut p, v)| {
                    p.x += v.vx;
                    p.y += v.vy;
                    p.z += v.vz;
                });
        });
        let t0 = Instant::now();
        for _ in 0..20 {
            sched.run(&mut world);
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut q = world.query::<&Pos>();
        let mut sum = 0.0f64;
        for p in q.iter(&world) {
            sum += p.x as f64 + p.y as f64 + p.z as f64;
        }
        chk = (sum * 4.0) as i64;
    }
    (best, chk)
}

fn bench_par_compute() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        world.spawn_batch((0..200_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
            Health { hp: 100, _max_hp: 100 },
        )));
        let mut sched = Schedule::default();
        sched.add_systems(|mut q: Query<(&mut Pos, &Vel, &mut Health)>| {
            q.par_iter_mut()
                .batching_strategy(BatchingStrategy::fixed(4_096))
                .for_each(|(mut p, v, mut h)| {
                    p.x += v.vx;
                    p.y += v.vy;
                    p.z += v.vz;
                    let mut s = h.hp as u32;
                    for _ in 0..64 {
                        s = s.wrapping_mul(1664525).wrapping_add(1013904223) ^ (s >> 13);
                    }
                    h.hp = (s & 0x00FF_FFFF) as i32;
                });
        });
        let t0 = Instant::now();
        for _ in 0..20 {
            sched.run(&mut world);
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut q = world.query::<(&Pos, &Health)>();
        let mut sum_hp = 0i64;
        let mut sum_pos = 0.0f64;
        for (p, h) in q.iter(&world) {
            sum_hp += h.hp as i64;
            sum_pos += p.x as f64 + p.y as f64 + p.z as f64;
        }
        chk = sum_hp + (sum_pos * 4.0) as i64;
    }
    (best, chk)
}

fn bench_par_frag16() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        for combo in 0..16u32 {
            let p = Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 };
            let v = Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 };
            let h = Health { hp: 100, _max_hp: 100 };
            match combo {
                0 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h))); }
                1 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1)))); }
                2 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag1(1)))); }
                3 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag1(1)))); }
                4 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag2(1)))); }
                5 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag2(1)))); }
                6 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag1(1), Tag2(1)))); }
                7 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag1(1), Tag2(1)))); }
                8 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag3(1)))); }
                9 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag3(1)))); }
                10 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag1(1), Tag3(1)))); }
                11 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag1(1), Tag3(1)))); }
                12 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag2(1), Tag3(1)))); }
                13 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag2(1), Tag3(1)))); }
                14 => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag1(1), Tag2(1), Tag3(1)))); }
                _ => { world.spawn_batch((0..31_250).map(move |_| (p, v, h, Tag0(1), Tag1(1), Tag2(1), Tag3(1)))); }
            }
        }
        let mut sched = Schedule::default();
        sched.add_systems(|mut q: Query<(&mut Pos, &Vel, &mut Health)>| {
            q.par_iter_mut()
                .batching_strategy(BatchingStrategy::fixed(8_192))
                .for_each(|(mut p, v, mut h)| {
                    p.x += v.vx;
                    p.y += v.vy;
                    p.z += v.vz;
                    let mut s = h.hp as u32;
                    for _ in 0..16 {
                        s = s.wrapping_mul(1664525).wrapping_add(1013904223) ^ (s >> 13);
                    }
                    h.hp = (s & 0x00FF_FFFF) as i32;
                });
        });
        let t0 = Instant::now();
        for _ in 0..20 {
            sched.run(&mut world);
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut q = world.query::<(&Pos, &Health)>();
        let mut sum_hp = 0i64;
        let mut sum_pos = 0.0f64;
        for (p, h) in q.iter(&world) {
            sum_hp += h.hp as i64;
            sum_pos += p.x as f64 + p.y as f64 + p.z as f64;
        }
        chk = sum_hp + (sum_pos * 4.0) as i64;
    }
    (best, chk)
}

fn emit(name: &str, (ns, chk): (u128, i64)) {
    println!("{},{},{}", name, ns, chk);
}

fn main() {
    emit("par_iter2_1m_x20", bench_par_iter2());
    emit("par_compute_200k_x20", bench_par_compute());
    emit("par_frag16_500k_x20", bench_par_frag16());
}
