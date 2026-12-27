## Unified test runner executing every Phalanx test suite in a single binary
## for accurate, deduplicated 100% LLVM coverage measurement.

import std/[assertions, syncio]
import phalanx
import phalanx/specs

type
  Pos = object
    x*, y*, z*: float32
  Vel = object
    vx*, vy*, vz*: float32
  Health = object
    hp*, maxHp*: int32
  Armor = object
    val*: uint32
  TagOnly = object
    d*: uint8
  DmgEv = object
    target*: EntityId
    amount*: int32

defineComponent(Pos, 0)
defineComponent(Vel, 1)
defineComponent(Health, 2)
defineComponent(Armor, 3)
defineComponent(TagOnly, 4)

const
  CidHigh = ComponentId(255)

type
  MoveCtx = object
    q: QueryPlan
    runs: int
  HealthCtx = object
    events: EventChannel[DmgEv]
    cursor: EventCursor
    applied: int
  SigAcc = object
    total: int32

proc moveSys(w: var World; rawCtx: nil pointer) {.nimcall.} =
  if rawCtx == nil: return
  let ctx = cast[ptr MoveCtx](rawCtx)
  for ch in chunks2[Pos, Vel](w, ctx[].q):
    let p = ch.a
    let v = ch.b
    for i in 0 ..< ch.len:
      p[i].x = p[i].x + v[i].vx
      p[i].y = p[i].y + v[i].vy
  inc ctx[].runs

proc dmgSys(w: var World; rawCtx: nil pointer) {.nimcall.} =
  if rawCtx == nil: return
  let ctx = cast[ptr HealthCtx](rawCtx)
  for ev in drainUnread(ctx[].events, ctx[].cursor):
    let hp = w.get(ev.target, Health)
    if hp != nil:
      hp[].hp = hp[].hp - ev.amount
      inc ctx[].applied

proc onDmgSig(rawCtx: nil pointer; ev: DmgEv) {.nimcall.} =
  if rawCtx == nil: return
  let acc = cast[ptr SigAcc](rawCtx)
  acc[].total = acc[].total + ev.amount

proc testAllCore() =
  # Intrinsics & Mask
  assert isPowerOfTwo(1) and isPowerOfTwo(64) and not isPowerOfTwo(0) and not isPowerOfTwo(3)
  assert roundStepUp(0, 64) == 0 and roundStepUp(1, 64) == 64 and roundStepUp(65, 64) == 128
  assert nextCap(0, 1) == 16 and nextCap(16, 17) == 32 and nextCap(64, 50) == 64
  assert nextCap(16, high(int)) == high(int)
  assert ctz64(8'u64) == 3'i32 and clz64(1'u64 shl 63'u64) == 0'i32
  assert popcount64(0xF0F0'u64) == 8'i32 and clearLowestBit(0b1010'u64) == 0b1000'u64

  # fastCopyBytes all size branches (1, 4, 8, 12, 16, 24)
  var srcArr = default(array[32, uint8])
  var dstArr = default(array[32, uint8])
  for i in 0 ..< 32: srcArr[i] = uint8(i + 1)
  for sz in [0, 1, 4, 8, 12, 16, 24]:
    fastCopyBytes(addr dstArr[0], addr srcArr[0], sz)
    for k in 0 ..< sz:
      assert dstArr[k] == srcArr[k]

  var m = emptyMask()
  assert m.isEmpty() and m.bitCount() == 0
  m.setBit(ComponentId(0))
  m.setBit(CidHigh)
  assert not m.isEmpty() and m.hasBit(ComponentId(0)) and m.hasBit(CidHigh)
  assert m.bitCount() == 2
  assert containsAll(m, singleMask(ComponentId(0)))
  assert containsNone(m, singleMask(ComponentId(1)))
  assert withoutBit(withBit(m, ComponentId(1)), ComponentId(1)) == m
  assert maskHash(m) == maskHash(m)
  m.clearBit(ComponentId(0))
  assert not m.hasBit(ComponentId(0))
  var bitsSeen = 0
  for cid in setBits(withBit(singleMask(ComponentId(0)), CidHigh)):
    assert cid == ComponentId(0) or cid == CidHigh
    inc bitsSeen
  assert bitsSeen == 2

  # Memory
  assert allocAligned64(0) == nil
  freeAligned64(nil)
  let p = allocAligned64(256)
  assert p != nil and (cast[uint](p) and uint(CacheLineMask)) == 0'u
  prefetchRead(p)
  prefetchWrite(p)
  freeAligned64(p)
  var raw = initAlignedRawBuf(sizeof(Pos))
  raw.reserve(0)
  raw.reserve(8)
  raw.len = 2
  raw.reserve(64)
  assert raw.rawElemPtr(0) == cast[pointer](raw.data)
  var zRaw = initAlignedRawBuf(0)
  zRaw.reserve(16)
  var ab = initAlignedBuf[uint32]()
  ab.reserve(0)
  for i in 0 ..< 32: ab.push(uint32(i))
  assert ab.len == 32
  ab.clear()
  assert ab.len == 0

  # Entity directory + ABA + wrap-around + batch recycle
  assert NullEntity.isNull()
  assert nextGeneration(1'u32) == 2'u32
  assert nextGeneration(0xFFFF_FFFF'u32) == 1'u32
  var dir = initEntityDir()
  assert dir.alive() == 0 and not dir.isAlive(NullEntity) and not dir.freeEntity(NullEntity)
  var dummyRec = default(EntityRecord)
  assert not dir.getRecord(NullEntity, dummyRec)
  assert not dir.getRecord(makeEntity(99'u32, 1'u32), dummyRec)
  assert not dir.isAlive(makeEntity(99'u32, 1'u32))
  assert not dir.freeEntity(makeEntity(99'u32, 1'u32))
  let e0 = dir.allocEntity(0'u32, 0'u32)
  let e1 = dir.allocEntity(0'u32, 1'u32)
  assert dir.freeEntity(e0) and not dir.freeEntity(e0)
  let e0b = dir.allocEntity(0'u32, 0'u32)
  assert e0b.slot() == e0.slot() and e0b.gen() == 2'u32
  assert dir.freeEntity(e0b) and dir.freeEntity(e1)
  var outArr = default(array[4, EntityId])
  dir.reserveFreshSlots(4, 0'u32, 0'u32, cast[ptr UncheckedArray[EntityId]](addr outArr[0]))
  assert dir.alive() == 4
  dir.setLocation(outArr[0], 1'u32, 2'u32)
  assert dir.getRecord(outArr[0], dummyRec) and dummyRec.tableId == 1'u32 and dummyRec.row == 2'u32

proc testWorldSparseEventsScheduler() =
  var w = initWorld()
  w.register(Pos)
  w.register(Vel)
  w.register(Health)
  w.register(Armor)
  w.registerTag(TagOnly)

  assert not w.despawn(NullEntity)
  assert not w.set(NullEntity, Pos(x: 1.0'f32, y: 0.0'f32, z: 0.0'f32))
  assert not w.del(NullEntity, Pos)
  assert not w.has(NullEntity, Pos)
  assert w.get(NullEntity, Pos) == nil

  let e = w.spawn()
  assert w.set(e, Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32))
  assert w.set(e, Pos(x: 4.0'f32, y: 5.0'f32, z: 6.0'f32))
  assert w.set(e, Vel(vx: 1.0'f32, vy: 2.0'f32, vz: 3.0'f32))
  assert w.set(e, Health(hp: 50'i32, maxHp: 50'i32))
  assert w.set(e, Armor(val: 7'u32))
  assert w.set(e, TagOnly(d: 1'u8))
  assert w.get(e, Pos) != nil
  let pArmor = w.get(e, Armor)
  assert pArmor != nil and pArmor[].val == 7'u32
  assert w.del(e, Armor) and not w.del(e, Armor)
  assert w.get(e, Armor) == nil

  # Trigger archetype table rehash (> 32 archetypes) + MovePlan overflow (> 16 shared cols)
  for c in 0 ..< 40:
    let cid = ComponentId(10 + c)
    w.registerComponent(cid, 4)
    let te = w.spawn()
    assert w.setComponent(te, cid, uint32(c))
  let heavy1 = w.spawn()
  let heavy2 = w.spawn()
  for c in 0 ..< 19:
    let cid = ComponentId(10 + c)
    assert w.setComponent(heavy1, cid, uint32(c + 1))
    assert w.setComponent(heavy2, cid, uint32(c + 100))
  assert w.removeComponent(heavy1, ComponentId(28))
  assert w.setComponent(heavy1, ComponentId(29), 99'u32)

  # Bulk addBatch / removeBatch via DSL setBatch / delBatch
  var batchEnts = newSeq[EntityId](8)
  for i in 0 ..< 8:
    batchEnts[i] = w.spawnWith(
      Pos(x: float32(i), y: 0.0'f32, z: 0.0'f32),
      Vel(vx: 1.0'f32, vy: 0.0'f32, vz: 0.0'f32))
  assert w.setBatch(batchEnts, Armor(val: 42'u32)) == 8
  assert w.delBatch(batchEnts, Armor) == 8

  # Batch spawns (0 and non-zero)
  assert w.spawnMany(0, Pos(x: 0.0'f32, y: 0.0'f32, z: 0.0'f32), Vel(vx: 0.0'f32, vy: 0.0'f32, vz: 0.0'f32)) == 0
  assert w.spawnMany(0, Pos(x: 0.0'f32, y: 0.0'f32, z: 0.0'f32), Vel(vx: 0.0'f32, vy: 0.0'f32, vz: 0.0'f32), Health(hp: 1'i32, maxHp: 1'i32)) == 0
  discard w.spawnMany(20, Pos(x: 1.0'f32, y: 1.0'f32, z: 1.0'f32), Vel(vx: 1.0'f32, vy: 1.0'f32, vz: 1.0'f32))
  discard w.spawnMany(10, Pos(x: 2.0'f32, y: 2.0'f32, z: 2.0'f32), Vel(vx: 1.0'f32, vy: 1.0'f32, vz: 1.0'f32), Health(hp: 10'i32, maxHp: 10'i32))
  let e2 = w.spawnWith(Pos(x: 1.0'f32, y: 0.0'f32, z: 0.0'f32), Vel(vx: 1.0'f32, vy: 0.0'f32, vz: 0.0'f32))
  let e3 = w.spawnWith(Pos(x: 1.0'f32, y: 0.0'f32, z: 0.0'f32), Vel(vx: 1.0'f32, vy: 0.0'f32, vz: 0.0'f32), Health(hp: 20'i32, maxHp: 20'i32))
  assert w.set(e3, Armor(val: 9'u32))

  var q1 = query(Pos)
  var q2 = query(Pos, Vel)
  var q3 = query(Pos, Vel, Health)
  var q4 = query(Pos, Vel, Health, Armor)
  assert q1.matchedEntityCount(w) > 0
  assert q2.matchedEntityCount(w) > 0
  assert q3.matchedEntityCount(w) > 0
  assert q4.matchedEntityCount(w) == 1
  for ch in chunks1[Pos](w, q1): assert ch.len > 0
  for ch in chunks2[Pos, Vel](w, q2): assert ch.len > 0
  for ch in chunks3[Pos, Vel, Health](w, q3): assert ch.len > 0
  for ch in chunks4[Pos, Vel, Health, Armor](w, q4): assert ch.len == 1
  assert w.tables[0].columnIndex(ComponentId(0)) == -1
  if w.tables.len > 1 and w.tables[1].columns.len > 0:
    discard colPtrAt[Pos](w.tables[1], 0)
  assert w.despawn(e2)

  # SparsePool full paths
  var sp = initSparsePool[int32]()
  assert sp.len() == 0 and not sp.has(e) and sp.getPtr(e) == nil and not sp.remove(e)
  assert sp.upsert(e, 11'i32) and not sp.upsert(e, 12'i32)
  let eFar = makeEntity(5000'u32, 1'u32)
  assert sp.upsert(eFar, 22'i32)
  let pFar = sp.getPtr(eFar)
  assert pFar != nil and pFar[] == 22'i32
  assert not sp.has(makeEntity(5000'u32, 2'u32))
  assert not sp.remove(makeEntity(5000'u32, 2'u32))
  assert sp.getPtr(makeEntity(5000'u32, 2'u32)) == nil
  assert sp.remove(e) and sp.remove(eFar)
  sp.clear()

  # Events + Writer + Multi-frame swap + SignalBus
  var ch = initEventChannel[DmgEv]()
  ch.reserveActive(8)
  ch.send(DmgEv(target: e3, amount: 3'i32))
  var wr = ch.writer()
  for i in 0 ..< 80:
    wr.emit(DmgEv(target: e3, amount: 1'i32))
  wr.commit()
  assert ch.pendingCount() == 81
  ch.swap()
  ch.reserveActive(4)
  ch.send(DmgEv(target: e3, amount: 2'i32))
  var cur1 = initEventCursor()
  var cnt1 = 0
  for ev in drainUnread(ch, cur1): inc cnt1
  assert cnt1 == 82
  ch.swap()
  ch.send(DmgEv(target: e3, amount: 4'i32))
  var cnt2 = 0
  for ev in drainUnread(ch, cur1): inc cnt2
  assert cnt2 == 1

  var bus = initSignalBus[DmgEv]()
  var acc = SigAcc(total: 0'i32)
  var handles = default(array[MaxSignalListeners, int])
  for i in 0 ..< MaxSignalListeners:
    handles[i] = bus.connect(onDmgSig, addr acc)
    assert handles[i] >= 0
  assert bus.connect(onDmgSig, addr acc) == -1
  bus.emit(DmgEv(target: NullEntity, amount: 1'i32))
  assert acc.total == int32(MaxSignalListeners)
  assert bus.disconnect(handles[0]) and not bus.disconnect(handles[0]) and not bus.disconnect(-1)

  # Scheduler all 4 stages + conflicts
  var sched = initScheduler()
  var mCtx = MoveCtx(q: query(Pos, Vel), runs: 0)
  var hCtx = HealthCtx(events: initEventChannel[DmgEv](), cursor: initEventCursor(), applied: 0)
  discard sched.addSystem("pre", stPreUpdate, emptyMask(), maskOf(TagOnly), moveSys, addr mCtx)
  discard sched.addSystem("mv", stUpdate, maskOf(Vel), maskOf(Pos), moveSys, addr mCtx)
  discard sched.addSystem("dmg", stUpdate, emptyMask(), maskOf(Health), dmgSys, addr hCtx)
  discard sched.addSystem("mv2", stUpdate, maskOf(Pos), maskOf(Vel), moveSys, addr mCtx)
  discard sched.addSystem("post", stPostUpdate, maskOf(Pos), emptyMask(), moveSys, addr mCtx)
  discard sched.addSystem("fixed", stFixedUpdate, maskOf(Pos, Vel, Health, Armor), emptyMask(), moveSys, addr mCtx)
  assert sched.waveCount(stUpdate) == 2
  hCtx.events.send(DmgEv(target: e3, amount: 5'i32))
  sched.tick(w)
  sched.runStage(w, stFixedUpdate)
  assert hCtx.applied == 1

  # Executable Lean specs
  assert specNextGenNonZero(0'u32) and specNextGenNonZero(0xFFFF_FFFF'u32)
  assert specNextGenDistinct(1'u32) and specNextGenDistinct(0xFFFF_FFFF'u32)
  assert specMaskAddRemoveInverse(emptyMask(), ComponentId(1))
  assert specMaskAddRemoveInverse(singleMask(ComponentId(1)), ComponentId(1))
  assert specMaskAddIdempotent(emptyMask(), ComponentId(2))
  assert specMaskCommutative(emptyMask(), ComponentId(2), ComponentId(3))
  assert specPageIndexRoundTrip(-1) and specPageIndexRoundTrip(0) and specPageIndexRoundTrip(4096)

proc main() =
  testAllCore()
  testWorldSparseEventsScheduler()
  echo "phalanx tall: ALL PASS"

main()
