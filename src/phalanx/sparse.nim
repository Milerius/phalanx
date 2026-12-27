## Paged Sparse-Set Tier for high-churn components and zero-fragmentation tags.
##
## Uses 4096-slot pages (`PageShift = 12`) allocated lazily via RAII
## `SparsePageBox` handles so memory scales with active pages rather than
## `max(entity.slot)`. Provides O(1) insert, remove, lookup, and dense
## contiguous 64B-aligned linear iteration without migrating archetype rows.

{.feature: "staticContracts".}

import ./intrinsics
import ./entity
import ./memory

const
  SparsePageShift* = 12
  SparsePageSize* = 1 shl SparsePageShift
  SparsePageMask* = SparsePageSize - 1
  EmptyDenseRow* = 0xFFFF_FFFF'u32

type
  SparsePage* = object
    rows*: array[SparsePageSize, uint32]

  SparsePageBox* = object
    ## Move-only RAII wrapper for one lazily allocated 4096-slot page.
    page*: nil ptr SparsePage

  SparsePool*[T] = object
    pages*: seq[SparsePageBox]
    denseEntities*: AlignedBuf[EntityId]
    denseValues*: AlignedBuf[T]

proc `=destroy`*(b: SparsePageBox) =
  if b.page != nil:
    dealloc(cast[pointer](b.page))

proc `=wasMoved`*(b: var SparsePageBox) =
  b.page = nil

proc `=copy`*(dest: var SparsePageBox; src: SparsePageBox) {.error.}

func initSparsePool*[T](): SparsePool[T] =
  result = SparsePool[T](
    pages: @[],
    denseEntities: initAlignedBuf[EntityId](),
    denseValues: initAlignedBuf[T]()
  )

proc allocEmptyPage(): ptr SparsePage {.noinline.} =
  let raw = alloc(sizeof(SparsePage))
  let words = cast[ptr UncheckedArray[uint64]](raw)
  for i in 0 ..< (SparsePageSize shr 1):
    words[i] = 0xFFFF_FFFF_FFFF_FFFF'u64
  result = cast[ptr SparsePage](raw)

proc growDense[T](p: var SparsePool[T]; needed: int) {.noinline, requires: needed >= 0.} =
  p.denseEntities.reserve(needed)
  p.denseValues.reserve(needed)

proc ensurePage[T](p: var SparsePool[T]; pageIdx: int) {.noinline, requires: pageIdx >= 0.} =
  if pageIdx >= p.pages.len:
    let targetLen = pageIdx + 1
    while p.pages.len < targetLen:
      p.pages.add(SparsePageBox(page: nil))
  if pageIdx < p.pages.len and p.pages[pageIdx].page == nil:
    p.pages[pageIdx].page = allocEmptyPage()

func len*[T](p: SparsePool[T]): int {.inline, ensures: result >= 0.} =
  if p.denseEntities.len < 0: return 0
  result = p.denseEntities.len

func has*[T](p: SparsePool[T]; e: EntityId): bool {.inline.} =
  let s = int(e.slot())
  if s < 0: return false
  let pageIdx = s shr SparsePageShift
  let pageOff = s and SparsePageMask
  if pageIdx >= p.pages.len: return false
  let pg = p.pages[pageIdx].page
  if pg == nil: return false
  let row = int(pg[].rows[pageOff])
  if row < 0 or row >= p.denseEntities.len: return false
  if p.denseEntities.data == nil: return false
  result = p.denseEntities.data[row] == e

proc upsert*[T](p: var SparsePool[T]; e: EntityId; val: T): bool {.inline.} =
  ## Inserts or overwrites `val` for `e`. Returns true if newly inserted.
  let s = int(e.slot())
  if s < 0: return false
  let pageIdx = s shr SparsePageShift
  let pageOff = s and SparsePageMask
  if unlikely(pageIdx >= p.pages.len or p.pages[pageIdx].page == nil):
    p.ensurePage(pageIdx)
  if pageIdx >= p.pages.len: return false
  let pg = p.pages[pageIdx].page
  if pg == nil: return false
  let existing = pg[].rows[pageOff]
  if existing != EmptyDenseRow:
    let r = int(existing)
    if r >= 0 and r < p.denseEntities.len and
       p.denseEntities.data != nil and p.denseValues.data != nil:
      p.denseEntities.data[r] = e
      p.denseValues.data[r] = val
      return false
  let row = p.denseEntities.len
  if unlikely(row >= p.denseEntities.cap or row >= p.denseValues.cap):
    if row >= 0 and row < high(int):
      p.growDense(row + 1)
  if p.denseEntities.data != nil and p.denseValues.data != nil:
    p.denseEntities.data[row] = e
    p.denseValues.data[row] = val
    p.denseEntities.len = row + 1
    p.denseValues.len = row + 1
    pg[].rows[pageOff] = uint32(row)
  result = true

proc remove*[T](p: var SparsePool[T]; e: EntityId): bool {.inline.} =
  ## O(1) swap-remove from dense arrays while preserving exact sparse bijection.
  let s = int(e.slot())
  if s < 0: return false
  let pageIdx = s shr SparsePageShift
  let pageOff = s and SparsePageMask
  if pageIdx >= p.pages.len: return false
  let pg = p.pages[pageIdx].page
  if pg == nil: return false
  let rawRow = pg[].rows[pageOff]
  if rawRow == EmptyDenseRow: return false
  let row = int(rawRow)
  let n = p.denseEntities.len
  if row < 0 or row >= n or p.denseEntities.data == nil: return false
  if p.denseEntities.data[row] != e: return false
  let last = n - 1
  if row < last:
    let moved = p.denseEntities.data[last]
    p.denseEntities.data[row] = moved
    if p.denseValues.data != nil:
      p.denseValues.data[row] = p.denseValues.data[last]
    let ms = int(moved.slot())
    if ms >= 0:
      let mPageIdx = ms shr SparsePageShift
      let mPageOff = ms and SparsePageMask
      if mPageIdx < p.pages.len:
        let mpg = p.pages[mPageIdx].page
        if mpg != nil:
          mpg[].rows[mPageOff] = uint32(row)
  pg[].rows[pageOff] = EmptyDenseRow
  p.denseEntities.len = last
  p.denseValues.len = last
  result = true

func getPtr*[T](p: SparsePool[T]; e: EntityId): nil ptr T {.inline.} =
  let s = int(e.slot())
  if s < 0: return nil
  let pageIdx = s shr SparsePageShift
  let pageOff = s and SparsePageMask
  if pageIdx >= p.pages.len: return nil
  let pg = p.pages[pageIdx].page
  if pg == nil: return nil
  let rawRow = pg[].rows[pageOff]
  if rawRow == EmptyDenseRow: return nil
  let row = int(rawRow)
  if row < 0 or row >= p.denseEntities.len: return nil
  if p.denseEntities.data == nil or p.denseValues.data == nil: return nil
  if p.denseEntities.data[row] != e: return nil
  result = addr p.denseValues.data[row]

proc clear*[T](p: var SparsePool[T]) =
  for i in 0 ..< p.pages.len:
    let pg = p.pages[i].page
    if pg != nil:
      for j in 0 ..< SparsePageSize:
        pg[].rows[j] = EmptyDenseRow
  p.denseEntities.len = 0
  p.denseValues.len = 0
