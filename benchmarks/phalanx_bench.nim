## Phalanx head-to-head benchmark suite (C/Clang & Native AArch64).
## Prints CSV rows: `bench_name,best_ns,checksum` for apples-to-apples comparison
## against EnTT, Flecs, and bevy_ecs with verified integer checksums.

import std/[syncio, monotimes]
import phalanx

type
  Pos = object
    x*, y*, z*, pad*: float32
  Vel = object
    vx*, vy*, vz*, pad*: float32
  Health = object
    hp*, maxHp*: int32
  Armor = object
    val*: uint32
  Status = object
    code*: int32
    ticks*: int32
  Tag0 = object
    d*: uint8
  Tag1 = object
    d*: uint8
  Tag2 = object
    d*: uint8
  Tag3 = object
    d*: uint8
  DamageEvent = object
    src*: uint32
    amount*: int32

defineComponent(Pos, 0)
defineComponent(Vel, 1)
defineComponent(Health, 2)
defineComponent(Armor, 3)
defineComponent(Tag0, 4)
defineComponent(Tag1, 5)
defineComponent(Tag2, 6)
defineComponent(Tag3, 7)

const
  Reps = 5

proc benchSpawnBatch(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    let t0 = getMonoTime().ticks
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    discard w.spawnMany(100_000,
      Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
      Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32))
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    chk = int64(w.entityCount())
  result = (best, chk)

proc benchIter2(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    discard w.spawnMany(100_000,
      Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
      Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32))
    var q = query(Pos, Vel)
    q.sync(w)
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 50:
      for ch in chunks2[Pos, Vel](w, q):
        let p = ch.a
        let v = ch.b
        for i in 0 ..< ch.len:
          p[i].x = p[i].x + v[i].vx
          p[i].y = p[i].y + v[i].vy
          p[i].z = p[i].z + v[i].vz
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sum: float64 = 0.0
    for ch in chunks2[Pos, Vel](w, q):
      let p = ch.a
      for i in 0 ..< ch.len:
        sum = sum + float64(p[i].x) + float64(p[i].y) + float64(p[i].z)
    chk = int64(sum * 4.0)
  result = (best, chk)

proc benchIter3(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    w.register(Health)
    discard w.spawnMany(100_000,
      Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
      Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32),
      Health(hp: 100'i32, maxHp: 100'i32))
    var q = query(Pos, Vel, Health)
    q.sync(w)
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 50:
      for ch in chunks3[Pos, Vel, Health](w, q):
        let p = ch.a
        let v = ch.b
        let h = ch.c
        for i in 0 ..< ch.len:
          p[i].x = p[i].x + v[i].vx
          p[i].y = p[i].y + v[i].vy
          p[i].z = p[i].z + v[i].vz
          h[i].hp = h[i].hp + 1'i32
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sumHp: int64 = 0
    for ch in chunks3[Pos, Vel, Health](w, q):
      let h = ch.c
      for i in 0 ..< ch.len:
        sumHp = sumHp + int64(h[i].hp)
    chk = sumHp
  result = (best, chk)

proc benchIterFrag16(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    w.register(Tag0)
    w.register(Tag1)
    w.register(Tag2)
    w.register(Tag3)
    for combo in 0 ..< 16:
      for k in 0 ..< 6250:
        let e = w.spawnWith(
          Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
          Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32))
        if (combo and 1) != 0: discard w.set(e, Tag0(d: 1'u8))
        if (combo and 2) != 0: discard w.set(e, Tag1(d: 1'u8))
        if (combo and 4) != 0: discard w.set(e, Tag2(d: 1'u8))
        if (combo and 8) != 0: discard w.set(e, Tag3(d: 1'u8))
    var q = query(Pos, Vel)
    q.sync(w)
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 50:
      for ch in chunks2[Pos, Vel](w, q):
        let p = ch.a
        let v = ch.b
        for i in 0 ..< ch.len:
          p[i].x = p[i].x + v[i].vx
          p[i].y = p[i].y + v[i].vy
          p[i].z = p[i].z + v[i].vz
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sum: float64 = 0.0
    for ch in chunks2[Pos, Vel](w, q):
      let p = ch.a
      for i in 0 ..< ch.len:
        sum = sum + float64(p[i].x) + float64(p[i].y) + float64(p[i].z)
    chk = int64(sum * 4.0)
  result = (best, chk)

proc benchSparseChurn(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    var ents = newSeq[EntityId](50_000)
    for i in 0 ..< 50_000:
      ents[i] = w.spawn()
    var sp = initSparsePool[Status]()
    let t0 = getMonoTime().ticks
    for i in 0 ..< 50_000:
      discard sp.upsert(ents[i], Status(code: int32(i and 7), ticks: 10'i32))
    var acc: int64 = 0
    if sp.denseValues.data != nil:
      for i in 0 ..< sp.denseValues.len:
        acc = acc + int64(sp.denseValues.data[i].ticks)
    for i in 0 ..< 50_000:
      discard sp.remove(ents[i])
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    chk = acc + int64(sp.len())
  result = (best, chk)

proc benchTableAddRemove(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    w.register(Armor)
    var ents = newSeq[EntityId](20_000)
    for i in 0 ..< 20_000:
      ents[i] = w.spawnWith(
        Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
        Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32))
    let t0 = getMonoTime().ticks
    for i in 0 ..< 20_000:
      discard w.set(ents[i], Armor(val: uint32(i)))
    for i in 0 ..< 20_000:
      discard w.del(ents[i], Armor)
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    chk = int64(w.entityCount())
  result = (best, chk)

proc benchEvents(): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var ch = initEventChannel[DamageEvent]()
    var cur = initEventCursor()
    var sum: int64 = 0
    let t0 = getMonoTime().ticks
    for frame in 0 ..< 10:
      var wr = ch.writer()
      for i in 0 ..< 100_000:
        wr.emit(DamageEvent(src: uint32(i), amount: int32((i and 15) + 1)))
      wr.commit()
      for ev in drainUnread(ch, cur):
        sum = sum + int64(ev.amount)
      ch.swap()
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    chk = sum
  result = (best, chk)

proc emit(name: string; res: tuple[ns: int64, chk: int64]) =
  echo name, ",", res.ns, ",", res.chk

proc main() =
  emit("spawn_batch_100k", benchSpawnBatch())
  emit("iter2_100k_x50", benchIter2())
  emit("iter3_100k_x50", benchIter3())
  emit("iter_frag16_100k_x50", benchIterFrag16())
  emit("churn_sparse_50k", benchSparseChurn())
  emit("add_remove_table_20k", benchTableAddRemove())
  emit("events_100k_x10", benchEvents())

main()
