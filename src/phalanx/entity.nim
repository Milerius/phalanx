## Generational entity handles and cache-aligned 16-byte entity directory.
##
## Each `EntityId` packs a 32-bit slot index and a 32-bit generation into a
## single `uint64` (native register on 64-bit CPUs and native `i64` on WASM32).
## Generation 0 is reserved for `NullEntity`; live generations start at 1 and
## skip 0 on wrap-around, guaranteeing ABA safety.

{.feature: "staticContracts".}

const
  InvalidSlot* = 0xFFFF_FFFF'u32
  InvalidTable* = 0xFFFF_FFFF'u32

type
  EntityId* = distinct uint64

  EntityRecord* = object
    ## Exactly 16 bytes (4 records per 64-byte cache line; shift-by-4 indexing).
    tableId*: uint32
    row*: uint32
    gen*: uint32
    nextFree*: uint32

const
  NullEntity* = EntityId(0'u64)

func `==`*(a, b: EntityId): bool {.inline.} =
  result = uint64(a) == uint64(b)

func makeEntity*(slot, gen: uint32): EntityId {.inline.} =
  result = EntityId((uint64(gen) shl 32'u64) or uint64(slot))

func slot*(e: EntityId): uint32 {.inline.} =
  result = uint32(uint64(e) and 0xFFFF_FFFF'u64)

func gen*(e: EntityId): uint32 {.inline.} =
  result = uint32(uint64(e) shr 32'u64)

func isNull*(e: EntityId): bool {.inline.} =
  result = uint64(e) == 0'u64

func nextGeneration*(g: uint32): uint32 {.inline, ensures: result != 0'u32.} =
  ## Monotonic generation bump skipping 0 so a live entity never aliases `NullEntity`.
  let bumped = g + 1'u32
  if bumped == 0'u32:
    result = 1'u32
  else:
    result = bumped

type
  EntityDir* = object
    records*: seq[EntityRecord]
    freeHead*: uint32
    freeCount*: int
    aliveCount*: int

func initEntityDir*(): EntityDir =
  result = EntityDir(
    records: @[],
    freeHead: InvalidSlot,
    freeCount: 0,
    aliveCount: 0
  )

func alive*(d: EntityDir): int {.inline, ensures: result >= 0.} =
  let c = d.aliveCount
  if c < 0: return 0
  result = c

func isAlive*(d: EntityDir; e: EntityId): bool {.inline.} =
  let g = e.gen()
  if g == 0'u32:
    return false
  let s = int(e.slot())
  if s < 0 or s >= d.records.len:
    return false
  let rec = d.records[s]
  result = rec.gen == g and rec.tableId != InvalidTable

func allocEntity*(d: var EntityDir; tableId, row: uint32): EntityId {.inline.} =
  ## O(1) entity allocation reusing the intrusive freelist when non-empty.
  if d.freeHead != InvalidSlot:
    let s = int(d.freeHead)
    if s >= 0 and s < d.records.len:
      let oldRec = d.records[s]
      d.records[s] = EntityRecord(
        tableId: tableId,
        row: row,
        gen: oldRec.gen,
        nextFree: InvalidSlot
      )
      d.freeHead = oldRec.nextFree
      d.freeCount = d.freeCount - 1
      d.aliveCount = d.aliveCount + 1
      return makeEntity(uint32(s), oldRec.gen)

  let s = uint32(d.records.len)
  d.records.add(EntityRecord(
    tableId: tableId,
    row: row,
    gen: 1'u32,
    nextFree: InvalidSlot
  ))
  d.aliveCount = d.aliveCount + 1
  result = makeEntity(s, 1'u32)

proc reserveFreshSlots*(d: var EntityDir; count: int; tableId: uint32;
                        startRow: uint32; outIds: ptr UncheckedArray[EntityId]) {.
    requires: count >= 0.} =
  ## Fast batch allocation used by `spawnBatch`: reuses freelist entries first,
  ## then bulk-appends remaining slots in a single resize.
  var written = 0
  while written < count and d.freeHead != InvalidSlot:
    {.invariant: written >= 0 and written <= count.}
    let s = int(d.freeHead)
    if s < 0 or s >= d.records.len:
      break
    let oldRec = d.records[s]
    d.records[s] = EntityRecord(
      tableId: tableId,
      row: startRow + uint32(written),
      gen: oldRec.gen,
      nextFree: InvalidSlot
    )
    d.freeHead = oldRec.nextFree
    d.freeCount = d.freeCount - 1
    outIds[written] = makeEntity(uint32(s), oldRec.gen)
    inc written

  let rem = count - written
  if rem > 0:
    let base = d.records.len
    if base <= high(int) - rem:
      let newLen = base + rem
      if newLen >= 0:
        d.records.setLen(newLen)
        for k in 0 ..< rem:
          let idx = base + k
          if idx >= 0 and idx < d.records.len:
            d.records[idx] = EntityRecord(
              tableId: tableId,
              row: startRow + uint32(written + k),
              gen: 1'u32,
              nextFree: InvalidSlot
            )
            outIds[written + k] = makeEntity(uint32(idx), 1'u32)
  d.aliveCount = d.aliveCount + count

func freeEntity*(d: var EntityDir; e: EntityId): bool {.inline.} =
  ## O(1) entity destruction: bumps generation (skipping 0) and pushes slot
  ## onto the intrusive freelist. Returns false if `e` was already dead.
  let g = e.gen()
  if g == 0'u32:
    return false
  let s = int(e.slot())
  if s < 0 or s >= d.records.len:
    return false
  let oldRec = d.records[s]
  if oldRec.gen != g or oldRec.tableId == InvalidTable:
    return false
  d.records[s] = EntityRecord(
    tableId: InvalidTable,
    row: 0'u32,
    gen: nextGeneration(g),
    nextFree: d.freeHead
  )
  d.freeHead = uint32(s)
  d.freeCount = d.freeCount + 1
  d.aliveCount = d.aliveCount - 1
  result = true

proc setLocation*(d: var EntityDir; e: EntityId; tableId, row: uint32) {.inline.} =
  let s = int(e.slot())
  if s >= 0 and s < d.records.len:
    let rec = addr d.records[s]
    rec[].tableId = tableId
    rec[].row = row

proc setRowOnly*(d: var EntityDir; e: EntityId; row: uint32) {.inline.} =
  let s = int(e.slot())
  if s >= 0 and s < d.records.len:
    d.records[s].row = row

func getLocation*(d: EntityDir; e: EntityId; outTid, outRow: var uint32): bool {.inline.} =
  let g = e.gen()
  if g == 0'u32:
    return false
  let s = int(e.slot())
  if s < 0 or s >= d.records.len:
    return false
  let rec = addr d.records[s]
  if rec[].gen != g or rec[].tableId == InvalidTable:
    return false
  outTid = rec[].tableId
  outRow = rec[].row
  result = true

func getRecord*(d: EntityDir; e: EntityId; outRec: var EntityRecord): bool {.inline.} =
  let g = e.gen()
  if g == 0'u32:
    return false
  let s = int(e.slot())
  if s < 0 or s >= d.records.len:
    return false
  let rec = d.records[s]
  if rec.gen != g or rec.tableId == InvalidTable:
    return false
  outRec = rec
  result = true
