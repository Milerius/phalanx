## Deterministic simulation fuzzer (50,000 randomized operations) verifying
## Phalanx World + SparsePool step-by-step against a brute-force reference oracle.

import std/[assertions, syncio]
import phalanx

const
  CidA = ComponentId(0)
  CidB = ComponentId(1)
  CidC = ComponentId(2)
  MaxOracleSlots = 512

type
  CompA = object
    v*: int64
  CompB = object
    x*, y*: int32
  CompC = object
    tag*: uint32

  OracleSlot = object
    alive: bool
    id: EntityId
    hasA, hasB, hasC, hasSparse: bool
    a: CompA
    b: CompB
    c: CompC
    sp: int32

  Rng = object
    s: uint64

func nextU64(r: var Rng): uint64 =
  r.s = r.s * 6364136223846793005'u64 + 1442695040888963407'u64
  result = r.s

func nextRange(r: var Rng; n: int): int =
  result = int((r.nextU64() shr 33'u64) mod uint64(n))

proc checkOracleParity(w: var World; sp: SparsePool[int32];
                       oracle: array[MaxOracleSlots, OracleSlot];
                       qAB: var QueryPlan; qABC: var QueryPlan) =
  var expectedAlive = 0
  var expectedAB = 0
  var expectedABC = 0
  var expectedSumA: int64 = 0
  var expectedSparse = 0

  for i in 0 ..< MaxOracleSlots:
    let o = oracle[i]
    if o.alive:
      inc expectedAlive
      assert w.isAlive(o.id)
      assert w.hasComponent(o.id, CidA) == o.hasA
      assert w.hasComponent(o.id, CidB) == o.hasB
      assert w.hasComponent(o.id, CidC) == o.hasC
      assert sp.has(o.id) == o.hasSparse
      if o.hasA:
        let pa = getComponentPtr[CompA](w, o.id, CidA)
        assert pa != nil and pa[].v == o.a.v
      if o.hasB:
        let pb = getComponentPtr[CompB](w, o.id, CidB)
        assert pb != nil and pb[].x == o.b.x and pb[].y == o.b.y
      if o.hasC:
        let pc = getComponentPtr[CompC](w, o.id, CidC)
        assert pc != nil and pc[].tag == o.c.tag
      if o.hasSparse:
        inc expectedSparse
        let ps = sp.getPtr(o.id)
        assert ps != nil and ps[] == o.sp
      if o.hasA and o.hasB:
        inc expectedAB
        expectedSumA = expectedSumA + o.a.v
        if o.hasC:
          inc expectedABC

  assert w.entityCount() == expectedAlive
  assert sp.len() == expectedSparse
  assert qAB.matchedEntityCount(w) == expectedAB
  assert qABC.matchedEntityCount(w) == expectedABC

  var actualSumA: int64 = 0
  for ch in chunks2[CompA, CompB](w, qAB):
    let colA = ch.a
    for j in 0 ..< ch.len:
      actualSumA = actualSumA + colA[j].v
  assert actualSumA == expectedSumA

proc main() =
  var w = initWorld()
  registerType[CompA](w, CidA)
  registerType[CompB](w, CidB)
  registerType[CompC](w, CidC)
  var sp = initSparsePool[int32]()
  var qAB = initQuery2(CidA, CidB)
  var qABC = initQuery3(CidA, CidB, CidC)

  var oracle = default(array[MaxOracleSlots, OracleSlot])
  var rng = Rng(s: 0xCAFEBABE_12345678'u64)
  var liveList: seq[int] = @[]

  const TotalSteps = 50_000
  for step in 0 ..< TotalSteps:
    let op = rng.nextRange(10)
    if (op < 3 or liveList.len == 0) and liveList.len < 256:
      # Spawn new entity
      var freeIdx = -1
      for i in 0 ..< MaxOracleSlots:
        if not oracle[i].alive:
          freeIdx = i
          break
      if freeIdx >= 0:
        let e = w.spawn()
        oracle[freeIdx] = OracleSlot(alive: true, id: e)
        liveList.add(freeIdx)
    elif op == 3 and liveList.len > 0:
      # Despawn random entity
      let li = rng.nextRange(liveList.len)
      let idx = liveList[li]
      let e = oracle[idx].id
      assert w.despawn(e)
      discard sp.remove(e)
      oracle[idx].alive = false
      oracle[idx].hasA = false
      oracle[idx].hasB = false
      oracle[idx].hasC = false
      oracle[idx].hasSparse = false
      liveList[li] = liveList[liveList.len - 1]
      liveList.setLen(liveList.len - 1)
    elif liveList.len > 0:
      let idx = liveList[rng.nextRange(liveList.len)]
      let e = oracle[idx].id
      let which = rng.nextRange(8)
      case which
      of 0:
        let v = CompA(v: int64(rng.nextRange(10000)))
        assert w.setComponent(e, CidA, v)
        oracle[idx].hasA = true
        oracle[idx].a = v
      of 1:
        let v = CompB(x: int32(rng.nextRange(1000)), y: int32(rng.nextRange(1000)))
        assert w.setComponent(e, CidB, v)
        oracle[idx].hasB = true
        oracle[idx].b = v
      of 2:
        let v = CompC(tag: uint32(rng.nextRange(1000)))
        assert w.setComponent(e, CidC, v)
        oracle[idx].hasC = true
        oracle[idx].c = v
      of 3:
        let removed = w.removeComponent(e, CidA)
        assert removed == oracle[idx].hasA
        oracle[idx].hasA = false
      of 4:
        let removed = w.removeComponent(e, CidB)
        assert removed == oracle[idx].hasB
        oracle[idx].hasB = false
      of 5:
        let removed = w.removeComponent(e, CidC)
        assert removed == oracle[idx].hasC
        oracle[idx].hasC = false
      of 6:
        let sv = int32(rng.nextRange(100000))
        let inserted = sp.upsert(e, sv)
        assert inserted == (not oracle[idx].hasSparse)
        oracle[idx].hasSparse = true
        oracle[idx].sp = sv
      else:
        let removed = sp.remove(e)
        assert removed == oracle[idx].hasSparse
        oracle[idx].hasSparse = false

    if (step and 127) == 0:
      checkOracleParity(w, sp, oracle, qAB, qABC)

  checkOracleParity(w, sp, oracle, qAB, qABC)
  echo "phalanx tsim_fuzz: PASS (", TotalSteps, " ops verified against oracle)"

main()
