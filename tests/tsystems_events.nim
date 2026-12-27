## Tests for Phalanx metaprogramming DSL, conflict-aware Scheduler,
## double-buffered EventChannel, and zero-alloc SignalBus.

import std/[assertions, syncio]
import phalanx

type
  Pos = object
    x*, y*: float32
  Vel = object
    vx*, vy*: float32
  Health = object
    hp*: int32
  DamageEvent = object
    target*: EntityId
    amount*: int32

defineComponent(Pos, 0)
defineComponent(Vel, 1)
defineComponent(Health, 2)

type
  MoveCtx = object
    q: QueryPlan
    runs: int

  HealthCtx = object
    q: QueryPlan
    events: EventChannel[DamageEvent]
    cursor: EventCursor
    applied: int

  SigAcc = object
    total: int32

proc moveSystem(w: var World; rawCtx: nil pointer) {.nimcall.} =
  if rawCtx == nil: return
  let ctx = cast[ptr MoveCtx](rawCtx)
  for ch in chunks2[Pos, Vel](w, ctx[].q):
    let p = ch.a
    let v = ch.b
    for i in 0 ..< ch.len:
      p[i].x = p[i].x + v[i].vx
      p[i].y = p[i].y + v[i].vy
  inc ctx[].runs

proc damageSystem(w: var World; rawCtx: nil pointer) {.nimcall.} =
  if rawCtx == nil: return
  let ctx = cast[ptr HealthCtx](rawCtx)
  for ev in drainUnread(ctx[].events, ctx[].cursor):
    let hp = w.get(ev.target, Health)
    if hp != nil:
      hp[].hp = hp[].hp - ev.amount
      inc ctx[].applied

proc onSignal(rawCtx: nil pointer; ev: DamageEvent) {.nimcall.} =
  if rawCtx == nil: return
  let acc = cast[ptr SigAcc](rawCtx)
  acc[].total = acc[].total + ev.amount

proc testDslAndScheduler() =
  var w = initWorld()
  w.register(Pos)
  w.register(Vel)
  w.register(Health)

  let e = w.spawnWith(Pos(x: 1.0'f32, y: 2.0'f32),
                      Vel(vx: 3.0'f32, vy: 4.0'f32),
                      Health(hp: 100'i32))
  assert w.has(e, Pos) and w.has(e, Vel) and w.has(e, Health)
  discard w.spawnMany(10, Pos(x: 0.0'f32, y: 0.0'f32), Vel(vx: 1.0'f32, vy: 1.0'f32))
  assert w.entityCount() == 11

  var moveCtx = MoveCtx(q: query(Pos, Vel), runs: 0)
  var healthCtx = HealthCtx(
    q: query(Health),
    events: initEventChannel[DamageEvent](),
    cursor: initEventCursor(),
    applied: 0
  )

  var sched = initScheduler()
  # Move writes Pos, reads Vel. Damage writes Health only -> DISJOINT -> packed in 1 wave!
  discard sched.addSystem("move", stUpdate, maskOf(Vel), maskOf(Pos), moveSystem, addr moveCtx)
  discard sched.addSystem("damage", stUpdate, emptyMask(), maskOf(Health), damageSystem, addr healthCtx)
  # Second system reading Pos conflicts with Move writing Pos -> must go to wave 2!
  discard sched.addSystem("move2", stUpdate, maskOf(Vel), maskOf(Pos), moveSystem, addr moveCtx)

  assert sched.waveCount(stUpdate) == 2

  healthCtx.events.send(DamageEvent(target: e, amount: 15'i32))
  healthCtx.events.send(DamageEvent(target: e, amount: 10'i32))
  sched.tick(w)

  let p = w.get(e, Pos)
  assert p != nil and p[].x == 7.0'f32 and p[].y == 10.0'f32
  let hp = w.get(e, Health)
  assert hp != nil and hp[].hp == 75'i32
  assert moveCtx.runs == 2
  assert healthCtx.applied == 2

  # Frame swap: previously read events are not re-read; new events across swap ARE read.
  healthCtx.events.swap()
  healthCtx.events.send(DamageEvent(target: e, amount: 5'i32))
  sched.tick(w)
  assert hp[].hp == 70'i32
  assert healthCtx.applied == 3

  # Multi-reader test: fresh cursor reads both previous and current buffers.
  var secondCursor = initEventCursor()
  var seen = 0
  for ev in drainUnread(healthCtx.events, secondCursor):
    inc seen
  assert seen == 3

  assert w.del(e, Health)
  assert not w.has(e, Health)

proc testSignalBus() =
  var bus = initSignalBus[DamageEvent]()
  var acc = SigAcc(total: 0'i32)
  let h1 = bus.connect(onSignal, addr acc)
  let h2 = bus.connect(onSignal, addr acc)
  assert h1 >= 0 and h2 >= 0 and h1 != h2
  assert bus.count == 2

  bus.emit(DamageEvent(target: NullEntity, amount: 7'i32))
  assert acc.total == 14'i32

  assert bus.disconnect(h1)
  assert not bus.disconnect(h1)
  assert not bus.disconnect(-1)
  bus.emit(DamageEvent(target: NullEntity, amount: 5'i32))
  assert acc.total == 19'i32

proc main() =
  testDslAndScheduler()
  testSignalBus()
  echo "phalanx tsystems_events: ALL PASS"

main()
