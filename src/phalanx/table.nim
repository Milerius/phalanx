## 64-byte cache-line aligned SoA Archetype Tables with O(1) edge cache.
##
## Every component column lives in its own 64B-aligned `AlignedRawBuf`,
## enabling hardware prefetcher streaming and Clang / Shoggoth SIMD
## vectorization across contiguous component arrays.
##
## Transition edges (`addEdges`, `removeEdges`) are direct-indexed by
## `ComponentId` for single-load O(1) archetype graph traversal.

{.feature: "staticContracts".}

import ./intrinsics
import ./mask
import ./entity
import ./memory

const
  NoColumn* = -1'i16
  NoEdge* = -1'i32
  MaxInlineMoveCols* = 16

type
  Column* = object
    compId*: ComponentId
    elemSize*: int
    buf*: AlignedRawBuf

  ColCopyOp* = object
    srcCol*: uint16
    dstCol*: uint16
    elemSize*: uint16
    pad*: uint16

  MovePlan* = object
    ## Precomputed column-transfer schedule cached on each archetype edge.
    ## Eliminates per-entity `colOfComp` lookups and fuses copy + swap-remove.
    dstTid*: int32
    sharedCount*: int32
    addedCol*: int16
    removedCol*: int16
    ops*: array[MaxInlineMoveCols, ColCopyOp]
    overflow*: seq[ColCopyOp]

  ArchetypeTable* = object
    id*: uint32
    mask*: ComponentMask
    len*: int
    cap*: int
    entities*: AlignedBuf[EntityId]
    columns*: seq[Column]
    colOfComp*: array[MaxComponents, int16]
    addEdges*: array[MaxComponents, int32]
    removeEdges*: array[MaxComponents, int32]

func initArchetypeTable*(id: uint32; mask: ComponentMask;
                         compSizes: array[MaxComponents, int]): ArchetypeTable =
  result = ArchetypeTable(
    id: id,
    mask: mask,
    len: 0,
    cap: 0,
    entities: initAlignedBuf[EntityId](),
    columns: @[]
  )
  for c in 0 ..< MaxComponents:
    result.colOfComp[c] = NoColumn
    result.addEdges[c] = NoEdge
    result.removeEdges[c] = NoEdge

  for cid in setBits(mask):
    let colIdx = result.columns.len
    let rawSz = compSizes[int(cid)]
    let sz = if rawSz < 0: 0 else: rawSz
    result.colOfComp[int(cid)] = int16(colIdx)
    result.columns.add(Column(
      compId: cid,
      elemSize: sz,
      buf: initAlignedRawBuf(sz, colIdx)
    ))

func buildMovePlan*(src, dst: ArchetypeTable; dstTid: int32;
                    addedCid, removedCid: int): MovePlan =
  ## Computes the exact column copy schedule from `src` to `dst` once per edge.
  result = MovePlan(
    dstTid: dstTid,
    sharedCount: 0'i32,
    addedCol: NoColumn,
    removedCol: NoColumn,
    overflow: @[]
  )
  if addedCid >= 0 and addedCid < MaxComponents:
    result.addedCol = dst.colOfComp[addedCid]
  if removedCid >= 0 and removedCid < MaxComponents:
    result.removedCol = src.colOfComp[removedCid]
  for sc in 0 ..< src.columns.len:
    let cid = src.columns[sc].compId
    let dc = int(dst.colOfComp[int(cid)])
    if dc >= 0 and dc < dst.columns.len:
      let sz = src.columns[sc].elemSize
      if sz > 0 and sz <= 65535:
        let op = ColCopyOp(
          srcCol: uint16(sc),
          dstCol: uint16(dc),
          elemSize: uint16(sz),
          pad: 0'u16
        )
        let idx = int(result.sharedCount)
        if idx >= 0 and idx < MaxInlineMoveCols:
          result.ops[idx] = op
        else:
          result.overflow.add(op)
        result.sharedCount = result.sharedCount + 1'i32

func hasComponent*(t: ArchetypeTable; cid: ComponentId): bool {.inline.} =
  result = t.colOfComp[int(cid)] != NoColumn

func columnIndex*(t: ArchetypeTable; cid: ComponentId): int {.inline,
    ensures: result >= -1 and result < MaxComponents.} =
  let c = int(t.colOfComp[int(cid)])
  if c < -1 or c >= MaxComponents:
    return -1
  result = c

proc reserveRows*(t: var ArchetypeTable; needed: int) {.noinline, requires: needed >= 0.} =
  ## Grows the entity array and every component column together in lockstep.
  if needed == 0 or needed <= t.cap:
    return
  let curCap = if t.cap < 0: 0 else: t.cap
  let curLen = if t.len < 0: 0 else: t.len
  let targetCap = nextCap(curCap, needed)
  t.entities.len = curLen
  t.entities.reserve(targetCap)
  for c in 0 ..< t.columns.len:
    t.columns[c].buf.reserveWithLen(targetCap, curLen)
  t.cap = targetCap

proc pushRowUninit*(t: var ArchetypeTable; e: EntityId): int {.inline,
    ensures: result >= 0.} =
  ## Appends an entity row, growing capacity if needed, and returns its row index.
  let row = if t.len < 0: 0 else: t.len
  if row < high(int):
    let nextLen = row + 1
    if unlikely(nextLen > t.cap):
      t.reserveRows(nextLen)
    if t.entities.data != nil:
      t.entities.data[row] = e
      t.entities.len = nextLen
    t.len = nextLen
  result = row

proc pushRowsUninit*(t: var ArchetypeTable; count: int): int {.inline,
    requires: count >= 0, ensures: result >= 0.} =
  ## Reserves and appends `count` contiguous rows in one O(1) amortized step.
  let startRow = if t.len < 0: 0 else: t.len
  if count > 0 and startRow <= high(int) - count:
    let newLen = startRow + count
    if newLen >= 0:
      if newLen > t.cap:
        t.reserveRows(newLen)
      t.entities.len = newLen
      t.len = newLen
  result = startRow

func colPtr*[T](t: ArchetypeTable; cid: ComponentId): nil ptr UncheckedArray[T] {.inline.} =
  let colIdx = int(t.colOfComp[int(cid)])
  if colIdx < 0 or colIdx >= t.columns.len:
    return nil
  result = cast[nil ptr UncheckedArray[T]](t.columns[colIdx].buf.data)

func colPtrAt*[T](t: ArchetypeTable; colIdx: int): nil ptr UncheckedArray[T] {.inline,
    requires: colIdx >= 0 and colIdx < t.columns.len.} =
  result = cast[nil ptr UncheckedArray[T]](t.columns[colIdx].buf.data)

proc writeComponent*[T](t: var ArchetypeTable; row: int; cid: ComponentId; val: T) {.inline,
    requires: row >= 0 and row < t.len.} =
  let colIdx = int(t.colOfComp[int(cid)])
  if colIdx >= 0 and colIdx < t.columns.len:
    let p = cast[nil ptr UncheckedArray[T]](t.columns[colIdx].buf.data)
    if p != nil:
      p[row] = val

proc writeColumnAt*[T](t: var ArchetypeTable; row, colIdx: int; val: T) {.inline.} =
  ## Direct column write using a precomputed `MovePlan.addedCol` index.
  if row >= 0 and row < t.len and colIdx >= 0 and colIdx < t.columns.len:
    let p = cast[nil ptr UncheckedArray[T]](t.columns[colIdx].buf.data)
    if p != nil:
      p[row] = val

proc copyAndSwapGeneric(dstData, srcData: ptr UncheckedArray[byte];
                        dstRow, srcRow, last, sz: int; needSwap: bool) {.noinline.} =
  if sz <= 0:
    return
  let dPtr = cast[pointer](cast[uint](dstData) + uint(dstRow * sz))
  let sPtr = cast[pointer](cast[uint](srcData) + uint(srcRow * sz))
  copyMem(dPtr, sPtr, sz)
  if needSwap:
    let lPtr = cast[pointer](cast[uint](srcData) + uint(last * sz))
    copyMem(sPtr, lPtr, sz)

proc copyAndSwapCol(dstData, srcData: ptr UncheckedArray[byte];
                    dstRow, srcRow, last, sz: int; needSwap: bool) {.inline.} =
  ## Single-dispatch copy `src[srcRow] -> dst[dstRow]` fused with optional
  ## swap-remove `src[last] -> src[srcRow]` on the same column pointers.
  if sz == 16:
    let d = cast[ptr UncheckedArray[uint64]](dstData)
    let s = cast[ptr UncheckedArray[uint64]](srcData)
    let dOff = dstRow shl 1
    let sOff = srcRow shl 1
    d[dOff] = s[sOff]
    d[dOff + 1] = s[sOff + 1]
    if needSwap:
      let lOff = last shl 1
      s[sOff] = s[lOff]
      s[sOff + 1] = s[lOff + 1]
  elif sz == 8:
    let d = cast[ptr UncheckedArray[uint64]](dstData)
    let s = cast[ptr UncheckedArray[uint64]](srcData)
    d[dstRow] = s[srcRow]
    if needSwap:
      s[srcRow] = s[last]
  elif sz == 4:
    let d = cast[ptr UncheckedArray[uint32]](dstData)
    let s = cast[ptr UncheckedArray[uint32]](srcData)
    d[dstRow] = s[srcRow]
    if needSwap:
      s[srcRow] = s[last]
  elif sz == 1:
    dstData[dstRow] = srcData[srcRow]
    if needSwap:
      srcData[srcRow] = srcData[last]
  else:
    copyAndSwapGeneric(dstData, srcData, dstRow, srcRow, last, sz, needSwap)

proc moveRowOverflow(dst: var ArchetypeTable; dstRow: int;
                     src: var ArchetypeTable; srcRow, last: int;
                     overflow: seq[ColCopyOp]; needSwap: bool) {.noinline.} =
  for k in 0 ..< overflow.len:
    let op = overflow[k]
    let sc = int(op.srcCol)
    let dc = int(op.dstCol)
    if sc >= 0 and sc < src.columns.len and dc >= 0 and dc < dst.columns.len:
      let sData = src.columns[sc].buf.data
      let dData = dst.columns[dc].buf.data
      if sData != nil and dData != nil:
        copyAndSwapCol(dData, sData, dstRow, srcRow, last, int(op.elemSize), needSwap)

proc moveRowFused*(dst: var ArchetypeTable; dstRow: int;
                   src: var ArchetypeTable; srcRow: int;
                   plan: ptr MovePlan): EntityId {.inline.} =
  ## Fused single-pass migration using a precomputed `MovePlan`: copies all
  ## shared columns `src[srcRow] -> dst[dstRow]`, swap-removes `src[last] -> src[srcRow]`
  ## in the same pass, and returns the relocated `EntityId` (or `NullEntity`).
  result = NullEntity
  if dstRow < 0 or dstRow >= dst.len or srcRow < 0 or srcRow >= src.len:
    return
  let last = src.len - 1
  let needSwap = srcRow < last
  if needSwap and src.entities.data != nil:
    let moved = src.entities.data[last]
    src.entities.data[srcRow] = moved
    result = moved
  let total = int(plan[].sharedCount)
  let inlineLim = if total < MaxInlineMoveCols: total else: MaxInlineMoveCols
  for k in 0 ..< inlineLim:
    let op = plan[].ops[k]
    let sc = int(op.srcCol)
    let dc = int(op.dstCol)
    if sc >= 0 and sc < src.columns.len and dc >= 0 and dc < dst.columns.len:
      let sData = src.columns[sc].buf.data
      let dData = dst.columns[dc].buf.data
      if sData != nil and dData != nil:
        copyAndSwapCol(dData, sData, dstRow, srcRow, last, int(op.elemSize), needSwap)
  if unlikely(plan[].overflow.len > 0):
    moveRowOverflow(dst, dstRow, src, srcRow, last, plan[].overflow, needSwap)
  if needSwap and plan[].removedCol >= 0'i16:
    let rc = int(plan[].removedCol)
    if rc >= 0 and rc < src.columns.len:
      let sz = src.columns[rc].elemSize
      let rData = src.columns[rc].buf.data
      if sz > 0 and rData != nil:
        let dstP = cast[pointer](cast[uint](rData) + uint(srcRow * sz))
        let srcP = cast[pointer](cast[uint](rData) + uint(last * sz))
        fastCopyBytes(dstP, srcP, sz)
  src.len = last
  src.entities.len = last

proc swapRemoveRow*(t: var ArchetypeTable; row: int): EntityId {.inline,
    requires: row >= 0 and row < t.len.} =
  ## O(1) swap-remove of `row`. Copies the last row's entity and component bytes
  ## into `row` and returns the moved `EntityId` (or `NullEntity` if `row` was last).
  let last = t.len - 1
  result = NullEntity
  if row < last:
    if t.entities.data != nil:
      let moved = t.entities.data[last]
      t.entities.data[row] = moved
      result = moved
    for c in 0 ..< t.columns.len:
      let sz = t.columns[c].elemSize
      if sz > 0 and t.columns[c].buf.data != nil:
        let dst = cast[pointer](cast[uint](t.columns[c].buf.data) + uint(row * sz))
        let src = cast[pointer](cast[uint](t.columns[c].buf.data) + uint(last * sz))
        fastCopyBytes(dst, src, sz)
  t.len = last
  t.entities.len = last

proc copySharedColumns*(dst: var ArchetypeTable; dstRow: int;
                        src: ArchetypeTable; srcRow: int) {.inline,
    requires: dstRow >= 0 and dstRow < dst.len and srcRow >= 0 and srcRow < src.len.} =
  ## Copies every component present in both `src` and `dst` from `srcRow` to `dstRow`.
  for sc in 0 ..< src.columns.len:
    let cid = src.columns[sc].compId
    let dc = int(dst.colOfComp[int(cid)])
    if dc >= 0 and dc < dst.columns.len:
      let sz = src.columns[sc].elemSize
      if sz > 0 and src.columns[sc].buf.data != nil and dst.columns[dc].buf.data != nil:
        let dstPtr = cast[pointer](cast[uint](dst.columns[dc].buf.data) + uint(dstRow * sz))
        let srcPtr = cast[pointer](cast[uint](src.columns[sc].buf.data) + uint(srcRow * sz))
        fastCopyBytes(dstPtr, srcPtr, sz)

proc swapRemoveRowChecked*(t: var ArchetypeTable; row: int): EntityId {.inline.} =
  ## Safe checked wrapper for callers indexing into a table sequence.
  if row < 0 or row >= t.len:
    return NullEntity
  result = swapRemoveRow(t, row)

proc copySharedColumnsChecked*(dst: var ArchetypeTable; dstRow: int;
                               src: ArchetypeTable; srcRow: int) {.inline.} =
  ## Safe checked wrapper for callers indexing into two distinct tables.
  if dstRow < 0 or dstRow >= dst.len or srcRow < 0 or srcRow >= src.len:
    return
  copySharedColumns(dst, dstRow, src, srcRow)

proc writeComponentChecked*[T](t: var ArchetypeTable; row: int;
                               cid: ComponentId; val: T) {.inline.} =
  if row < 0 or row >= t.len:
    return
  writeComponent(t, row, cid, val)
