use bevy_ecs::prelude::*;
use std::time::Instant;

#[derive(Component, Clone, Copy)]
struct Pos { x: f32, y: f32, z: f32, _pad: f32 }

#[derive(Component, Clone, Copy)]
struct Vel { vx: f32, vy: f32, vz: f32, _pad: f32 }

#[derive(Component, Clone, Copy)]
struct Health { hp: i32, _max_hp: i32 }

#[derive(Component, Clone, Copy)]
struct Armor { _val: u32 }

#[derive(Component, Clone, Copy)]
#[component(storage = "SparseSet")]
struct Status { _code: i32, ticks: i32 }

#[derive(Component, Clone, Copy)] struct Tag0(u8);
#[derive(Component, Clone, Copy)] struct Tag1(u8);
#[derive(Component, Clone, Copy)] struct Tag2(u8);
#[derive(Component, Clone, Copy)] struct Tag3(u8);

#[derive(Event, Clone, Copy)]
struct DamageEvent { _src: u32, amount: i32 }

const REPS: usize = 5;

fn bench_spawn_batch() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let t0 = Instant::now();
        let mut world = World::new();
        world.spawn_batch((0..100_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
        )));
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        chk = world.entities().len() as i64;
    }
    (best, chk)
}

fn bench_iter2() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        world.spawn_batch((0..100_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
        )));
        let mut q = world.query::<(&mut Pos, &Vel)>();
        let t0 = Instant::now();
        for _ in 0..50 {
            for (mut p, v) in q.iter_mut(&mut world) {
                p.x += v.vx;
                p.y += v.vy;
                p.z += v.vz;
            }
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut sum = 0.0f64;
        for (p, _) in q.iter(&world) {
            sum += p.x as f64 + p.y as f64 + p.z as f64;
        }
        chk = (sum * 4.0) as i64;
    }
    (best, chk)
}

fn bench_iter3() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        world.spawn_batch((0..100_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
            Health { hp: 100, _max_hp: 100 },
        )));
        let mut q = world.query::<(&mut Pos, &Vel, &mut Health)>();
        let t0 = Instant::now();
        for _ in 0..50 {
            for (mut p, v, mut h) in q.iter_mut(&mut world) {
                p.x += v.vx;
                p.y += v.vy;
                p.z += v.vz;
                h.hp += 1;
            }
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut sum_hp = 0i64;
        for (_, _, h) in q.iter(&world) {
            sum_hp += h.hp as i64;
        }
        chk = sum_hp;
    }
    (best, chk)
}

fn bench_iter_frag16() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        for combo in 0..16 {
            for _ in 0..6250 {
                let mut e = world.spawn((
                    Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
                    Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
                ));
                if (combo & 1) != 0 { e.insert(Tag0(1)); }
                if (combo & 2) != 0 { e.insert(Tag1(1)); }
                if (combo & 4) != 0 { e.insert(Tag2(1)); }
                if (combo & 8) != 0 { e.insert(Tag3(1)); }
            }
        }
        let mut q = world.query::<(&mut Pos, &Vel)>();
        let t0 = Instant::now();
        for _ in 0..50 {
            for (mut p, v) in q.iter_mut(&mut world) {
                p.x += v.vx;
                p.y += v.vy;
                p.z += v.vz;
            }
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        let mut sum = 0.0f64;
        for (p, _) in q.iter(&world) {
            sum += p.x as f64 + p.y as f64 + p.z as f64;
        }
        chk = (sum * 4.0) as i64;
    }
    (best, chk)
}

fn bench_sparse_churn() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        let ents: Vec<Entity> = (0..50_000).map(|_| world.spawn_empty().id()).collect();
        let mut q = world.query::<&Status>();
        let t0 = Instant::now();
        for (i, &e) in ents.iter().enumerate() {
            world.entity_mut(e).insert(Status { _code: (i & 7) as i32, ticks: 10 });
        }
        let mut acc = 0i64;
        for s in q.iter(&world) {
            acc += s.ticks as i64;
        }
        for &e in &ents {
            world.entity_mut(e).remove::<Status>();
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        chk = acc + q.iter(&world).count() as i64;
    }
    (best, chk)
}

fn bench_table_add_remove() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut world = World::new();
        let ents: Vec<Entity> = world.spawn_batch((0..20_000).map(|_| (
            Pos { x: 1.0, y: 2.0, z: 3.0, _pad: 0.0 },
            Vel { vx: 0.25, vy: 0.5, vz: 0.75, _pad: 0.0 },
        ))).collect();
        let t0 = Instant::now();
        for (i, &e) in ents.iter().enumerate() {
            world.entity_mut(e).insert(Armor { _val: i as u32 });
        }
        for &e in &ents {
            world.entity_mut(e).remove::<Armor>();
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        chk = world.entities().len() as i64;
    }
    (best, chk)
}

fn bench_events() -> (u128, i64) {
    let mut best = u128::MAX;
    let mut chk = 0i64;
    for _ in 0..REPS {
        let mut events = Events::<DamageEvent>::default();
        let mut cursor = events.get_cursor();
        let mut sum = 0i64;
        let t0 = Instant::now();
        for _ in 0..10 {
            for i in 0..100_000 {
                events.send(DamageEvent { _src: i as u32, amount: (i & 15) + 1 });
            }
            for ev in cursor.read(&events) {
                sum += ev.amount as i64;
            }
            events.update();
        }
        let dt = t0.elapsed().as_nanos();
        if dt < best { best = dt; }
        chk = sum;
    }
    (best, chk)
}

fn emit(name: &str, r: (u128, i64)) {
    println!("{},{},{}", name, r.0, r.1);
}

fn main() {
    emit("spawn_batch_100k", bench_spawn_batch());
    emit("iter2_100k_x50", bench_iter2());
    emit("iter3_100k_x50", bench_iter3());
    emit("iter_frag16_100k_x50", bench_iter_frag16());
    emit("churn_sparse_50k", bench_sparse_churn());
    emit("add_remove_table_20k", bench_table_add_remove());
    emit("events_100k_x10", bench_events());
}
