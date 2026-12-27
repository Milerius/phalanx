## Epoch-cached Query Plans and zero-overhead auto-vectorizable SoA iterators.
##
## `QueryPlan` caches matching `TableId`s and pre-resolved column indices,
## revalidating in a single integer compare (`q.epoch == w.archetypeEpoch`).
## Inline `chunks1..4` iterators yield non-nil 64B-aligned `ptr UncheckedArray`
## column views so Clang NEON/AVX, Shoggoth AArch64, and WASM32 all emit tight
## counted loops with zero closures and zero per-element bounds checks.

{.feature: "staticContracts".}

import ./intrinsics
import ./mask
import ./table
import ./world

const
  MaxQueryCols* = 4

type
  MatchedTable* = object
    tableId*: uint32
    cols*: array[MaxQueryCols, int16]

  QueryPlan* = object
    includeMask*: ComponentMask
    excludeMask*: ComponentMask
    queryCids*: array[MaxQueryCols, ComponentId]
    arity*: int
    epoch*: uint32
    matches*: seq[MatchedTable]

  Chunk1*[A] = object
    len*: int
    a*: ptr UncheckedArray[A]

  Chunk2*[A, B] = object
    len*: int
    a*: ptr UncheckedArray[A]
    b*: ptr UncheckedArray[B]

  Chunk3*[A, B, C] = object
    len*: int
    a*: ptr UncheckedArray[A]
    b*: ptr UncheckedArray[B]
    c*: ptr UncheckedArray[C]

  Chunk4*[A, B, C, D] = object
    len*: int
    a*: ptr UncheckedArray[A]
    b*: ptr UncheckedArray[B]
    c*: ptr UncheckedArray[C]
    d*: ptr UncheckedArray[D]

func initQuery1*(cid0: ComponentId; exclude: ComponentMask = emptyMask()): QueryPlan =
  result = QueryPlan(
    includeMask: singleMask(cid0),
    excludeMask: exclude,
    queryCids: [cid0, ComponentId(0), ComponentId(0), ComponentId(0)],
    arity: 1,
    epoch: 0'u32,
    matches: @[]
  )

func initQuery2*(cid0, cid1: ComponentId; exclude: ComponentMask = emptyMask()): QueryPlan =
  result = QueryPlan(
    includeMask: withBit(singleMask(cid0), cid1),
    excludeMask: exclude,
    queryCids: [cid0, cid1, ComponentId(0), ComponentId(0)],
    arity: 2,
    epoch: 0'u32,
    matches: @[]
  )

func initQuery3*(cid0, cid1, cid2: ComponentId;
                 exclude: ComponentMask = emptyMask()): QueryPlan =
  result = QueryPlan(
    includeMask: withBit(withBit(singleMask(cid0), cid1), cid2),
    excludeMask: exclude,
    queryCids: [cid0, cid1, cid2, ComponentId(0)],
    arity: 3,
    epoch: 0'u32,
    matches: @[]
  )

func initQuery4*(cid0, cid1, cid2, cid3: ComponentId;
                 exclude: ComponentMask = emptyMask()): QueryPlan =
  result = QueryPlan(
    includeMask: withBit(withBit(withBit(singleMask(cid0), cid1), cid2), cid3),
    excludeMask: exclude,
    queryCids: [cid0, cid1, cid2, cid3],
    arity: 4,
    epoch: 0'u32,
    matches: @[]
  )

func refresh*(q: var QueryPlan; w: World) {.noinline.} =
  ## Rebuilds matching table list when `w.archetypeEpoch` advances.
  q.matches.setLen(0)
  for tid in 0 ..< w.tables.len:
    let m = w.tables[tid].mask
    if containsAll(m, q.includeMask) and containsNone(m, q.excludeMask):
      var mt = MatchedTable(
        tableId: uint32(tid),
        cols: [NoColumn, NoColumn, NoColumn, NoColumn]
      )
      let ar = if q.arity > MaxQueryCols: MaxQueryCols else: q.arity
      for k in 0 ..< ar:
        mt.cols[k] = w.tables[tid].colOfComp[int(q.queryCids[k])]
      q.matches.add(mt)
  q.epoch = w.archetypeEpoch

func sync*(q: var QueryPlan; w: World) {.inline.} =
  if q.epoch != w.archetypeEpoch:
    q.refresh(w)

func matchedEntityCount*(q: var QueryPlan; w: World): int {.inline, ensures: result >= 0.} =
  q.sync(w)
  var total = 0
  for mIdx in 0 ..< q.matches.len:
    {.invariant: total >= 0.}
    let tid = int(q.matches[mIdx].tableId)
    if tid >= 0 and tid < w.tables.len:
      let n = w.tables[tid].len
      if n > 0:
        let next = total + n
        if next >= total:
          total = next
  result = total

iterator chunks1*[A](w: World; q: var QueryPlan): Chunk1[A] {.inline.} =
  q.sync(w)
  for mIdx in 0 ..< q.matches.len:
    let tid = int(q.matches[mIdx].tableId)
    let c0 = int(q.matches[mIdx].cols[0])
    if tid >= 0 and tid < w.tables.len and c0 >= 0 and c0 < w.tables[tid].columns.len:
      let n = w.tables[tid].len
      if n > 0:
        let pA = cast[nil ptr UncheckedArray[A]](w.tables[tid].columns[c0].buf.data)
        if pA != nil:
          yield Chunk1[A](len: n, a: assumeAligned64(pA))

iterator chunks2*[A, B](w: World; q: var QueryPlan): Chunk2[A, B] {.inline.} =
  q.sync(w)
  for mIdx in 0 ..< q.matches.len:
    let tid = int(q.matches[mIdx].tableId)
    let c0 = int(q.matches[mIdx].cols[0])
    let c1 = int(q.matches[mIdx].cols[1])
    if tid >= 0 and tid < w.tables.len and
       c0 >= 0 and c0 < w.tables[tid].columns.len and
       c1 >= 0 and c1 < w.tables[tid].columns.len:
      let n = w.tables[tid].len
      if n > 0:
        let pA = cast[nil ptr UncheckedArray[A]](w.tables[tid].columns[c0].buf.data)
        let pB = cast[nil ptr UncheckedArray[B]](w.tables[tid].columns[c1].buf.data)
        if pA != nil and pB != nil:
          yield Chunk2[A, B](len: n, a: assumeAligned64(pA), b: assumeAligned64(pB))

iterator chunks3*[A, B, C](w: World; q: var QueryPlan): Chunk3[A, B, C] {.inline.} =
  q.sync(w)
  for mIdx in 0 ..< q.matches.len:
    let tid = int(q.matches[mIdx].tableId)
    let c0 = int(q.matches[mIdx].cols[0])
    let c1 = int(q.matches[mIdx].cols[1])
    let c2 = int(q.matches[mIdx].cols[2])
    if tid >= 0 and tid < w.tables.len and
       c0 >= 0 and c0 < w.tables[tid].columns.len and
       c1 >= 0 and c1 < w.tables[tid].columns.len and
       c2 >= 0 and c2 < w.tables[tid].columns.len:
      let n = w.tables[tid].len
      if n > 0:
        let pA = cast[nil ptr UncheckedArray[A]](w.tables[tid].columns[c0].buf.data)
        let pB = cast[nil ptr UncheckedArray[B]](w.tables[tid].columns[c1].buf.data)
        let pC = cast[nil ptr UncheckedArray[C]](w.tables[tid].columns[c2].buf.data)
        if pA != nil and pB != nil and pC != nil:
          yield Chunk3[A, B, C](
            len: n,
            a: assumeAligned64(pA),
            b: assumeAligned64(pB),
            c: assumeAligned64(pC)
          )

iterator chunks4*[A, B, C, D](w: World; q: var QueryPlan): Chunk4[A, B, C, D] {.inline.} =
  q.sync(w)
  for mIdx in 0 ..< q.matches.len:
    let tid = int(q.matches[mIdx].tableId)
    let c0 = int(q.matches[mIdx].cols[0])
    let c1 = int(q.matches[mIdx].cols[1])
    let c2 = int(q.matches[mIdx].cols[2])
    let c3 = int(q.matches[mIdx].cols[3])
    if tid >= 0 and tid < w.tables.len and
       c0 >= 0 and c0 < w.tables[tid].columns.len and
       c1 >= 0 and c1 < w.tables[tid].columns.len and
       c2 >= 0 and c2 < w.tables[tid].columns.len and
       c3 >= 0 and c3 < w.tables[tid].columns.len:
      let n = w.tables[tid].len
      if n > 0:
        let pA = cast[nil ptr UncheckedArray[A]](w.tables[tid].columns[c0].buf.data)
        let pB = cast[nil ptr UncheckedArray[B]](w.tables[tid].columns[c1].buf.data)
        let pC = cast[nil ptr UncheckedArray[C]](w.tables[tid].columns[c2].buf.data)
        let pD = cast[nil ptr UncheckedArray[D]](w.tables[tid].columns[c3].buf.data)
        if pA != nil and pB != nil and pC != nil and pD != nil:
          yield Chunk4[A, B, C, D](
            len: n,
            a: assumeAligned64(pA),
            b: assumeAligned64(pB),
            c: assumeAligned64(pC),
            d: assumeAligned64(pD)
          )
