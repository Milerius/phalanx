## Core ECS World orchestrator: component registry, O(1) cached archetype
## graph transitions, batch spawning, and zero-overhead table access.
##
## No mutable globals: multiple independent `World` instances can coexist
## safely across threads or WASM instances.

{.feature: "staticContracts".}

import ./intrinsics
import ./mask
import ./entity
import ./memory
import ./table

const
  HashEmpty = -1'i32
  InitialHashCap = 64

type
  HashEntry = object
    hash: uint64
    tableId: int32

  World* = object
    entities*: EntityDir
    tables*: seq[ArchetypeTable]
    compSizes*: array[MaxComponents, int]
    compRegistered*: array[MaxComponents, bool]
    compCount*: int
    archetypeEpoch*: uint32
    hashSlots: seq[HashEntry]
    hashMask: uint64
    hashCount: int

func initHashSlots(cap: int): seq[HashEntry] {.requires: cap > 0.} =
  result = newSeq[HashEntry](cap)
  for i in 0 ..< result.len:
    result[i] = HashEntry(hash: 0'u64, tableId: HashEmpty)

func hashInsert(slots: var seq[HashEntry]; mask: uint64; h: uint64; tid: int32) =
  let n = slots.len
  if n == 0: return
  var idx = int(h and mask)
  for step in 0 ..< n:
    if idx >= 0 and idx < slots.len:
      if slots[idx].tableId == HashEmpty:
        slots[idx] = HashEntry(hash: h, tableId: tid)
        return
      idx = int((uint64(idx) + 1'u64) and mask)

func rehashTables(w: var World) {.noinline.} =
  let oldCap = w.hashSlots.len
  let newCap = if oldCap < InitialHashCap: InitialHashCap else: oldCap shl 1
  var fresh = initHashSlots(newCap)
  let newMask = uint64(newCap - 1)
  for i in 0 ..< w.tables.len:
    let h = maskHash(w.tables[i].mask)
    hashInsert(fresh, newMask, h, int32(i))
  w.hashSlots = move fresh
  w.hashMask = newMask
  w.hashCount = w.tables.len

func findTableByMask*(w: World; m: ComponentMask): int32 {.inline.} =
  ## O(1) open-addressed archetype lookup by exact `ComponentMask`.
  let n = w.hashSlots.len
  if n == 0:
    return NoEdge
  let h = maskHash(m)
  var idx = int(h and w.hashMask)
  for step in 0 ..< n:
    if idx >= 0 and idx < w.hashSlots.len:
      let entry = w.hashSlots[idx]
      if entry.tableId == HashEmpty:
        return NoEdge
      if entry.hash == h:
        let tid = int(entry.tableId)
        if tid >= 0 and tid < w.tables.len and w.tables[tid].mask == m:
          return entry.tableId
      idx = int((uint64(idx) + 1'u64) and w.hashMask)
  result = NoEdge

func getOrCreateTable*(w: var World; m: ComponentMask): uint32 {.noinline.} =
  ## Returns the existing archetype table ID for `m` or creates a new one.
  let found = w.findTableByMask(m)
  if found >= 0'i32:
    return uint32(found)
  let tid = uint32(w.tables.len)
  w.tables.add(initArchetypeTable(tid, m, w.compSizes))
  if (w.hashCount + 1) * 2 >= w.hashSlots.len:
    w.rehashTables()
  else:
    let h = maskHash(m)
    hashInsert(w.hashSlots, w.hashMask, h, int32(tid))
    inc w.hashCount
  w.archetypeEpoch = w.archetypeEpoch + 1'u32
  result = tid

func initWorld*(): World =
  ## Initializes an empty `World` with table 0 reserved for the empty archetype.
  result = World(
    entities: initEntityDir(),
    tables: @[],
    compCount: 0,
    archetypeEpoch: 1'u32,
    hashSlots: initHashSlots(InitialHashCap),
    hashMask: uint64(InitialHashCap - 1),
    hashCount: 0
  )
  for c in 0 ..< MaxComponents:
    result.compSizes[c] = 0
    result.compRegistered[c] = false
  discard result.getOrCreateTable(emptyMask())

func registerComponent*(w: var World; cid: ComponentId; elemSize: int) {.
    requires: elemSize >= 0.} =
  ## Registers component ID `cid` with byte size `elemSize` (0 for pure tags).
  w.compSizes[int(cid)] = elemSize
  if not w.compRegistered[int(cid)]:
    w.compRegistered[int(cid)] = true
    inc w.compCount

func registerType*[T](w: var World; cid: ComponentId) {.inline.} =
  w.registerComponent(cid, sizeof(T))

func entityCount*(w: World): int {.inline, ensures: result >= 0.} =
  result = w.entities.alive()

func isAlive*(w: World; e: EntityId): bool {.inline.} =
  result = w.entities.isAlive(e)

proc spawn*(w: var World): EntityId {.inline.} =
  ## Spawns an empty entity in table 0 in O(1).
  if w.tables.len == 0:
    return NullEntity
  let row = w.tables[0].len
  let e = w.entities.allocEntity(0'u32, uint32(row))
  if w.tables.len > 0:
    discard w.tables[0].pushRowUninit(e)
  result = e

proc despawn*(w: var World; e: EntityId): bool {.inline.} =
  ## O(1) entity destruction with swap-remove relocation in its archetype table.
  var rec = EntityRecord(tableId: InvalidTable, row: 0'u32, gen: 0'u32, nextFree: InvalidSlot)
  if not w.entities.getRecord(e, rec):
    return false
  let tid = int(rec.tableId)
  let row = int(rec.row)
  if tid >= 0 and tid < w.tables.len:
    let moved = w.tables[tid].swapRemoveRowChecked(row)
    if not moved.isNull():
      w.entities.setLocation(moved, rec.tableId, rec.row)
  result = w.entities.freeEntity(e)

func resolveAddEdge(w: var World; srcTid: int; cid: ComponentId): int {.inline,
    requires: srcTid >= 0 and srcTid < w.tables.len.} =
  let cached = w.tables[srcTid].addEdges[int(cid)]
  if cached >= 0'i32:
    return int(cached)
  let dstMask = withBit(w.tables[srcTid].mask, cid)
  let dstTid = int(w.getOrCreateTable(dstMask))
  if srcTid < w.tables.len:
    w.tables[srcTid].addEdges[int(cid)] = int32(dstTid)
  if dstTid >= 0 and dstTid < w.tables.len:
    w.tables[dstTid].removeEdges[int(cid)] = int32(srcTid)
  result = dstTid

func resolveRemoveEdge(w: var World; srcTid: int; cid: ComponentId): int {.inline,
    requires: srcTid >= 0 and srcTid < w.tables.len.} =
  let cached = w.tables[srcTid].removeEdges[int(cid)]
  if cached >= 0'i32:
    return int(cached)
  let dstMask = withoutBit(w.tables[srcTid].mask, cid)
  let dstTid = int(w.getOrCreateTable(dstMask))
  if srcTid < w.tables.len:
    w.tables[srcTid].removeEdges[int(cid)] = int32(dstTid)
  if dstTid >= 0 and dstTid < w.tables.len:
    w.tables[dstTid].addEdges[int(cid)] = int32(srcTid)
  result = dstTid

proc migrateEntity(w: var World; e: EntityId; srcTid, srcRow, dstTid: int): int {.inline.} =
  if srcTid < 0 or srcTid >= w.tables.len or dstTid < 0 or dstTid >= w.tables.len:
    return -1
  if srcTid == dstTid:
    return srcRow
  if srcRow < 0 or srcRow >= w.tables[srcTid].len:
    return -1
  let dstRow = w.tables[dstTid].pushRowUninit(e)
  let dstPtr = addr w.tables[dstTid]
  let srcPtr = addr w.tables[srcTid]
  copySharedColumnsChecked(dstPtr[], dstRow, srcPtr[], srcRow)
  let moved = swapRemoveRowChecked(srcPtr[], srcRow)
  if not moved.isNull():
    w.entities.setLocation(moved, uint32(srcTid), uint32(srcRow))
  w.entities.setLocation(e, uint32(dstTid), uint32(dstRow))
  result = dstRow

proc setComponent*[T](w: var World; e: EntityId; cid: ComponentId; val: T): bool {.inline.} =
  ## Adds or overwrites component `cid` on entity `e` using O(1) edge caching.
  var rec = EntityRecord(tableId: InvalidTable, row: 0'u32, gen: 0'u32, nextFree: InvalidSlot)
  if not w.entities.getRecord(e, rec):
    return false
  let srcTid = int(rec.tableId)
  let srcRow = int(rec.row)
  if srcTid < 0 or srcTid >= w.tables.len:
    return false
  if w.tables[srcTid].hasComponent(cid):
    w.tables[srcTid].writeComponentChecked(srcRow, cid, val)
    return true
  let dstTid = w.resolveAddEdge(srcTid, cid)
  let dstRow = w.migrateEntity(e, srcTid, srcRow, dstTid)
  if dstRow >= 0 and dstTid >= 0 and dstTid < w.tables.len:
    w.tables[dstTid].writeComponentChecked(dstRow, cid, val)
    return true
  result = false

proc removeComponent*(w: var World; e: EntityId; cid: ComponentId): bool {.inline.} =
  ## Removes component `cid` from entity `e` via O(1) cached graph edge.
  var rec = EntityRecord(tableId: InvalidTable, row: 0'u32, gen: 0'u32, nextFree: InvalidSlot)
  if not w.entities.getRecord(e, rec):
    return false
  let srcTid = int(rec.tableId)
  let srcRow = int(rec.row)
  if srcTid < 0 or srcTid >= w.tables.len:
    return false
  if not w.tables[srcTid].hasComponent(cid):
    return false
  let dstTid = w.resolveRemoveEdge(srcTid, cid)
  let dstRow = w.migrateEntity(e, srcTid, srcRow, dstTid)
  result = dstRow >= 0

func hasComponent*(w: World; e: EntityId; cid: ComponentId): bool {.inline.} =
  var rec = EntityRecord(tableId: InvalidTable, row: 0'u32, gen: 0'u32, nextFree: InvalidSlot)
  if not w.entities.getRecord(e, rec):
    return false
  let tid = int(rec.tableId)
  if tid < 0 or tid >= w.tables.len:
    return false
  result = w.tables[tid].hasComponent(cid)

func getComponentPtr*[T](w: World; e: EntityId; cid: ComponentId): nil ptr T {.inline.} =
  var rec = EntityRecord(tableId: InvalidTable, row: 0'u32, gen: 0'u32, nextFree: InvalidSlot)
  if not w.entities.getRecord(e, rec):
    return nil
  let tid = int(rec.tableId)
  let row = int(rec.row)
  if tid < 0 or tid >= w.tables.len:
    return nil
  if row < 0 or row >= w.tables[tid].len:
    return nil
  let col = colPtr[T](w.tables[tid], cid)
  if col == nil:
    return nil
  result = addr col[row]

proc spawn2*[A, B](w: var World; cidA: ComponentId; a: A;
                   cidB: ComponentId; b: B): EntityId {.inline.} =
  ## Direct archetype spawn: zero intermediate edge migrations.
  let m = withBit(singleMask(cidA), cidB)
  let tid = w.getOrCreateTable(m)
  let tIdx = int(tid)
  if tIdx < 0 or tIdx >= w.tables.len:
    return NullEntity
  let row = w.tables[tIdx].len
  let e = w.entities.allocEntity(tid, uint32(row))
  let actualRow = w.tables[tIdx].pushRowUninit(e)
  if actualRow >= 0 and tIdx < w.tables.len:
    w.tables[tIdx].writeComponentChecked(actualRow, cidA, a)
    w.tables[tIdx].writeComponentChecked(actualRow, cidB, b)
  result = e

proc spawn3*[A, B, C](w: var World; cidA: ComponentId; a: A;
                      cidB: ComponentId; b: B;
                      cidC: ComponentId; c: C): EntityId {.inline.} =
  ## Direct 3-component archetype spawn: zero intermediate migrations.
  let m = withBit(withBit(singleMask(cidA), cidB), cidC)
  let tid = w.getOrCreateTable(m)
  let tIdx = int(tid)
  if tIdx < 0 or tIdx >= w.tables.len:
    return NullEntity
  let row = w.tables[tIdx].len
  let e = w.entities.allocEntity(tid, uint32(row))
  let actualRow = w.tables[tIdx].pushRowUninit(e)
  if actualRow >= 0 and tIdx < w.tables.len:
    w.tables[tIdx].writeComponentChecked(actualRow, cidA, a)
    w.tables[tIdx].writeComponentChecked(actualRow, cidB, b)
    w.tables[tIdx].writeComponentChecked(actualRow, cidC, c)
  result = e

proc spawnBatch2*[A, B](w: var World; count: int;
                        cidA: ComponentId; initA: A;
                        cidB: ComponentId; initB: B): int {.requires: count >= 0.} =
  ## Bulk-spawns `count` entities straight into archetype `{cidA, cidB}` in one
  ## allocation with tight linear fills. Returns start row in the target table.
  if count == 0:
    return 0
  let m = withBit(singleMask(cidA), cidB)
  let tid = w.getOrCreateTable(m)
  let tIdx = int(tid)
  if tIdx < 0 or tIdx >= w.tables.len:
    return 0
  let startRow = w.tables[tIdx].pushRowsUninit(count)
  if w.tables[tIdx].entities.data != nil:
    let entDst = cast[ptr UncheckedArray[EntityId]](
      cast[uint](w.tables[tIdx].entities.data) + uint(startRow * sizeof(EntityId))
    )
    w.entities.reserveFreshSlots(count, tid, uint32(startRow), entDst)
  let colA = colPtr[A](w.tables[tIdx], cidA)
  let colB = colPtr[B](w.tables[tIdx], cidB)
  if colA != nil and colB != nil:
    for i in 0 ..< count:
      let r = startRow + i
      colA[r] = initA
      colB[r] = initB
  result = startRow

proc spawnBatch3*[A, B, C](w: var World; count: int;
                           cidA: ComponentId; initA: A;
                           cidB: ComponentId; initB: B;
                           cidC: ComponentId; initC: C): int {.requires: count >= 0.} =
  ## Bulk-spawns `count` entities straight into archetype `{cidA, cidB, cidC}`.
  if count == 0:
    return 0
  let m = withBit(withBit(singleMask(cidA), cidB), cidC)
  let tid = w.getOrCreateTable(m)
  let tIdx = int(tid)
  if tIdx < 0 or tIdx >= w.tables.len:
    return 0
  let startRow = w.tables[tIdx].pushRowsUninit(count)
  if w.tables[tIdx].entities.data != nil:
    let entDst = cast[ptr UncheckedArray[EntityId]](
      cast[uint](w.tables[tIdx].entities.data) + uint(startRow * sizeof(EntityId))
    )
    w.entities.reserveFreshSlots(count, tid, uint32(startRow), entDst)
  let colA = colPtr[A](w.tables[tIdx], cidA)
  let colB = colPtr[B](w.tables[tIdx], cidB)
  let colC = colPtr[C](w.tables[tIdx], cidC)
  if colA != nil and colB != nil and colC != nil:
    for i in 0 ..< count:
      let r = startRow + i
      colA[r] = initA
      colB[r] = initB
      colC[r] = initC
  result = startRow
