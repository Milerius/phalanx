## Comprehensive unit & invariant test suite for Phalanx ECS.
## Compiled and verified across C/Clang, Native AArch64, and WASM32.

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

const
  CidPos = ComponentId(0)
  CidVel = ComponentId(1)
  CidHealth = ComponentId(2)
  CidArmor = ComponentId(3)
  CidFrozen = ComponentId(4)
  CidHigh = ComponentId(255)

proc testIntrinsicsAndMask() =
  assert isPowerOfTwo(1)
  assert isPowerOfTwo(64)
  assert not isPowerOfTwo(0)
  assert not isPowerOfTwo(3)
  assert roundStepUp(0, 64) == 0
  assert roundStepUp(1, 64) == 64
  assert roundStepUp(64, 64) == 64
  assert roundStepUp(65, 64) == 128
  assert nextCap(0, 1) == 16
  assert nextCap(16, 17) == 32
  assert nextCap(64, 50) == 64
  assert ctz64(8'u64) == 3'i32
  assert clz64(1'u64 shl 63'u64) == 0'i32
  assert popcount64(0xF0F0'u64) == 8'i32
  assert clearLowestBit(0b1010'u64) == 0b1000'u64

  var m = emptyMask()
  assert m.isEmpty()
  assert m.bitCount() == 0
  m.setBit(CidPos)
  m.setBit(CidHigh)
  assert not m.isEmpty()
  assert m.hasBit(CidPos)
  assert m.hasBit(CidHigh)
  assert not m.hasBit(CidVel)
  assert m.bitCount() == 2
  assert containsAll(m, singleMask(CidPos))
  assert containsNone(m, singleMask(CidVel))
  assert not containsNone(m, singleMask(CidHigh))
  let m2 = withoutBit(withBit(m, CidVel), CidVel)
  assert m2 == m
  assert maskHash(m2) == maskHash(m)
  m.clearBit(CidPos)
  assert not m.hasBit(CidPos)
  assert m.bitCount() == 1

  var countBits = 0
  for cid in setBits(withBit(singleMask(CidPos), CidHigh)):
    assert cid == CidPos or cid == CidHigh
    inc countBits
  assert countBits == 2

proc testMemoryAlignment() =
  let pNull = allocAligned64(0)
  assert pNull == nil
  freeAligned64(nil)

  let p = allocAligned64(1024)
  assert p != nil
  assert (cast[uint](p) and uint(CacheLineMask)) == 0'u
  freeAligned64(p)

  var raw = initAlignedRawBuf(sizeof(Pos))
  raw.reserve(0)
  raw.reserve(10)
  assert raw.cap >= 16
  assert raw.data != nil
  assert (cast[uint](raw.data) and uint(CacheLineMask)) == 0'u
  let ePtr = raw.rawElemPtr(0)
  assert ePtr == cast[pointer](raw.data)
  raw.len = 2
  raw.reserve(64)
  assert raw.cap >= 64

  var zeroRaw = initAlignedRawBuf(0)
  zeroRaw.reserve(32)
  assert zeroRaw.cap >= 32

  var buf = initAlignedBuf[uint32]()
  for i in 0 ..< 40:
    buf.push(uint32(i * 3))
  assert buf.len == 40
  assert buf.data != nil
  assert (cast[uint](buf.data) and uint(CacheLineMask)) == 0'u
  assert buf.data[39] == 117'u32
  buf.clear()
  assert buf.len == 0

proc testEntityLifecycleAndABA() =
  assert NullEntity.isNull()
  assert nextGeneration(1'u32) == 2'u32
  assert nextGeneration(0xFFFF_FFFF'u32) == 1'u32

  var dir = initEntityDir()
  assert dir.alive() == 0
  assert not dir.isAlive(NullEntity)
  assert not dir.freeEntity(NullEntity)

  let e0 = dir.allocEntity(0'u32, 0'u32)
  let e1 = dir.allocEntity(0'u32, 1'u32)
  assert dir.alive() == 2
  assert dir.isAlive(e0) and dir.isAlive(e1)
  assert e0 != e1
  assert dir.freeEntity(e0)
  assert not dir.isAlive(e0)
  assert not dir.freeEntity(e0)

  let e0New = dir.allocEntity(0'u32, 0'u32)
  assert e0New.slot() == e0.slot()
  assert e0New.gen() == 2'u32
  assert e0New != e0
  assert not dir.isAlive(e0)
  assert dir.isAlive(e0New)

proc testWorldArchetypesAndQueries() =
  var w = initWorld()
  registerType[Pos](w, CidPos)
  registerType[Vel](w, CidVel)
  registerType[Health](w, CidHealth)
  registerType[Armor](w, CidArmor)
  w.registerComponent(CidFrozen, 0)

  let e0 = w.spawn()
  assert w.isAlive(e0)
  assert w.entityCount() == 1
  assert not w.hasComponent(e0, CidPos)
  assert w.setComponent(e0, CidPos, Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32))
  assert w.hasComponent(e0, CidPos)
  assert w.setComponent(e0, CidPos, Pos(x: 4.0'f32, y: 5.0'f32, z: 6.0'f32))
  assert w.setComponent(e0, CidVel, Vel(vx: 1.0'f32, vy: 2.0'f32, vz: 3.0'f32))

  let p0 = getComponentPtr[Pos](w, e0, CidPos)
  assert p0 != nil
  assert p0[].x == 4.0'f32

  let e1 = w.spawn2(CidPos, Pos(x: 10.0'f32, y: 0.0'f32, z: 0.0'f32),
                    CidVel, Vel(vx: 2.0'f32, vy: 0.0'f32, vz: 0.0'f32))
  let e2 = w.spawn3(CidPos, Pos(x: 20.0'f32, y: 0.0'f32, z: 0.0'f32),
                    CidVel, Vel(vx: 3.0'f32, vy: 0.0'f32, vz: 0.0'f32),
                    CidHealth, Health(hp: 100'i32, maxHp: 100'i32))
  assert w.setComponent(e2, CidArmor, Armor(val: 50'u32))

  discard w.spawnBatch2(100, CidPos, Pos(x: 1.0'f32, y: 1.0'f32, z: 1.0'f32),
                             CidVel, Vel(vx: 0.5'f32, vy: 0.5'f32, vz: 0.5'f32))
  discard w.spawnBatch3(50, CidPos, Pos(x: 2.0'f32, y: 2.0'f32, z: 2.0'f32),
                            CidVel, Vel(vx: 1.0'f32, vy: 1.0'f32, vz: 1.0'f32),
                            CidHealth, Health(hp: 50'i32, maxHp: 50'i32))
  assert w.entityCount() == 153

  var q1 = initQuery1(CidPos)
  var q2 = initQuery2(CidPos, CidVel)
  var q3 = initQuery3(CidPos, CidVel, CidHealth)
  var q4 = initQuery4(CidPos, CidVel, CidHealth, CidArmor)
  var qExcl = initQuery2(CidPos, CidVel, singleMask(CidHealth))

  assert q1.matchedEntityCount(w) == 153
  assert q2.matchedEntityCount(w) == 153
  assert q3.matchedEntityCount(w) == 51
  assert q4.matchedEntityCount(w) == 1
  assert qExcl.matchedEntityCount(w) == 102

  for ch in chunks2[Pos, Vel](w, q2):
    let pos = ch.a
    let vel = ch.b
    for i in 0 ..< ch.len:
      pos[i].x = pos[i].x + vel[i].vx
      pos[i].y = pos[i].y + vel[i].vy
      pos[i].z = pos[i].z + vel[i].vz

  let p1 = getComponentPtr[Pos](w, e1, CidPos)
  assert p1 != nil and p1[].x == 12.0'f32

  for ch in chunks1[Pos](w, q1):
    let pos = ch.a
    for i in 0 ..< ch.len:
      pos[i].z = pos[i].z + 1.0'f32

  for ch in chunks3[Pos, Vel, Health](w, q3):
    let hp = ch.c
    for i in 0 ..< ch.len:
      hp[i].hp = hp[i].hp - 1'i32

  for ch in chunks4[Pos, Vel, Health, Armor](w, q4):
    let arm = ch.d
    for i in 0 ..< ch.len:
      arm[i].val = arm[i].val + 1'u32

  let a2 = getComponentPtr[Armor](w, e2, CidArmor)
  assert a2 != nil and a2[].val == 51'u32

  assert w.removeComponent(e1, CidVel)
  assert not w.hasComponent(e1, CidVel)
  assert not w.removeComponent(e1, CidVel)
  assert w.despawn(e0)
  assert not w.despawn(e0)
  assert not w.isAlive(e0)
  assert w.entityCount() == 152

proc testSparsePool() =
  var sp = initSparsePool[int32]()
  let e0 = makeEntity(0'u32, 1'u32)
  let e1 = makeEntity(5000'u32, 1'u32)
  let e2 = makeEntity(10000'u32, 1'u32)
  let stale = makeEntity(5000'u32, 2'u32)

  assert sp.len() == 0
  assert not sp.has(e0)
  assert sp.upsert(e0, 10'i32)
  assert sp.upsert(e1, 20'i32)
  assert sp.upsert(e2, 30'i32)
  assert not sp.upsert(e1, 25'i32)
  assert sp.len() == 3
  assert sp.has(e1) and not sp.has(stale)

  let p1 = sp.getPtr(e1)
  assert p1 != nil and p1[] == 25'i32
  assert sp.getPtr(stale) == nil

  assert sp.remove(e1)
  assert not sp.has(e1)
  assert not sp.remove(e1)
  assert sp.len() == 2
  let p2 = sp.getPtr(e2)
  assert p2 != nil and p2[] == 30'i32

  sp.clear()
  assert sp.len() == 0
  assert not sp.has(e0)

proc testExecutableLeanSpecs() =
  assert specNextGenNonZero(0'u32)
  assert specNextGenNonZero(0xFFFF_FFFF'u32)
  assert specNextGenDistinct(1'u32)
  assert specNextGenDistinct(0xFFFF_FFFF'u32)
  let m = singleMask(CidPos)
  assert specMaskAddRemoveInverse(m, CidVel)
  assert specMaskAddRemoveInverse(m, CidPos)
  assert specMaskAddIdempotent(m, CidVel)
  assert specMaskCommutative(m, CidVel, CidHigh)
  assert specPageIndexRoundTrip(0)
  assert specPageIndexRoundTrip(4095)
  assert specPageIndexRoundTrip(4096)
  assert specPageIndexRoundTrip(123456)

proc main() =
  testIntrinsicsAndMask()
  testMemoryAlignment()
  testEntityLifecycleAndABA()
  testWorldArchetypesAndQueries()
  testSparsePool()
  testExecutableLeanSpecs()
  echo "phalanx tcore: ALL PASS"

main()
