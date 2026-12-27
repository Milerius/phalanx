## Portable 64-byte cache-line aligned memory allocator and zero-cost views.
##
## Built directly on Nimony's native allocator (`alloc` / `dealloc`) with
## explicit 64-byte alignment via a stored base-pointer header immediately
## preceding the aligned region. Works identically with zero platform ifdefs
## across C/Clang (`nimony c`), native AArch64 (`nimony n`), and WASM32
## linear memory (`nimony w`).

{.feature: "staticContracts".}

import ./intrinsics

const
  HeaderBytes = sizeof(uint)
  AlignPadBytes = CacheLineBytes + HeaderBytes

proc allocAligned64*(byteCount: int): nil pointer {.inline, requires: byteCount >= 0.} =
  ## Allocates at least `byteCount` bytes aligned to `CacheLineBytes` (64B).
  ## Returns `nil` when `byteCount == 0`.
  if byteCount == 0:
    return nil
  let total = byteCount + AlignPadBytes
  let raw = alloc(total)
  let rawAddr = cast[uint](raw)
  let minAligned = rawAddr + uint(HeaderBytes)
  let alignedAddr = (minAligned + uint(CacheLineMask)) and (not uint(CacheLineMask))
  let headerSlot = cast[ptr uint](alignedAddr - uint(HeaderBytes))
  headerSlot[] = rawAddr
  result = cast[pointer](alignedAddr)

proc freeAligned64*(p: nil pointer) {.inline.} =
  ## Frees a pointer obtained from `allocAligned64` (safe no-op on `nil`).
  if p == nil:
    return
  let alignedAddr = cast[uint](p)
  let headerSlot = cast[ptr uint](alignedAddr - uint(HeaderBytes))
  let rawAddr = headerSlot[]
  dealloc(cast[pointer](rawAddr))

type
  AlignedRawBuf* = object
    ## Type-erased 64-byte aligned contiguous byte storage for SoA columns.
    ## Move-only to guarantee zero accidental buffer aliasing or double-free.
    data*: nil ptr UncheckedArray[byte]
    len*: int
    cap*: int
    elemSize*: int

proc `=destroy`*(b: AlignedRawBuf) =
  if b.data != nil:
    freeAligned64(cast[pointer](b.data))

proc `=wasMoved`*(b: var AlignedRawBuf) =
  b.data = nil
  b.len = 0
  b.cap = 0

proc `=copy`*(dest: var AlignedRawBuf; src: AlignedRawBuf) {.error.}

func initAlignedRawBuf*(elemSize: int): AlignedRawBuf {.inline, requires: elemSize >= 0.} =
  result = AlignedRawBuf(data: nil, len: 0, cap: 0, elemSize: elemSize)

proc reserve*(b: var AlignedRawBuf; needed: int) {.noinline, requires: needed >= 0.} =
  ## Ensures capacity for at least `needed` elements, preserving existing bytes.
  if needed == 0 or needed <= b.cap:
    return
  let curCap = if b.cap < 0: 0 else: b.cap
  let targetCap = nextCap(curCap, needed)
  if b.elemSize <= 0:
    b.cap = targetCap
    return
  let newBytes = targetCap * b.elemSize
  if newBytes <= 0:
    return
  let fresh = allocAligned64(newBytes)
  if fresh != nil:
    if b.data != nil and b.len > 0:
      copyMem(fresh, cast[pointer](b.data), b.len * b.elemSize)
    if b.data != nil:
      freeAligned64(cast[pointer](b.data))
    b.data = cast[ptr UncheckedArray[byte]](fresh)
    b.cap = targetCap

func rawElemPtr*(b: AlignedRawBuf; row: int): pointer {.inline,
    requires: row >= 0 and row < b.cap and b.data != nil.} =
  let base = cast[uint](b.data)
  let off = uint(row * b.elemSize)
  result = cast[pointer](base + off)

type
  AlignedBuf*[T] = object
    ## Typed 64-byte aligned contiguous array (Constantine-grade SoA storage).
    data*: nil ptr UncheckedArray[T]
    len*: int
    cap*: int

proc `=destroy`*[T](b: AlignedBuf[T]) =
  if b.data != nil:
    freeAligned64(cast[pointer](b.data))

proc `=wasMoved`*[T](b: var AlignedBuf[T]) =
  b.data = nil
  b.len = 0
  b.cap = 0

proc `=copy`*[T](dest: var AlignedBuf[T]; src: AlignedBuf[T]) {.error.}

func initAlignedBuf*[T](): AlignedBuf[T] {.inline.} =
  result = AlignedBuf[T](data: nil, len: 0, cap: 0)

proc reserve*[T](b: var AlignedBuf[T]; needed: int) {.noinline, requires: needed >= 0.} =
  if needed == 0 or needed <= b.cap:
    return
  let curCap = if b.cap < 0: 0 else: b.cap
  let targetCap = nextCap(curCap, needed)
  let newBytes = targetCap * sizeof(T)
  if newBytes <= 0:
    return
  let fresh = allocAligned64(newBytes)
  if fresh != nil:
    if b.data != nil and b.len > 0:
      copyMem(fresh, cast[pointer](b.data), b.len * sizeof(T))
    if b.data != nil:
      freeAligned64(cast[pointer](b.data))
    b.data = cast[ptr UncheckedArray[T]](fresh)
    b.cap = targetCap

proc push*[T](b: var AlignedBuf[T]; val: T) {.inline.} =
  let n = b.len
  if unlikely(n >= b.cap):
    b.reserve(n + 1)
  if b.data != nil:
    b.data[n] = val
    b.len = n + 1

func clear*[T](b: var AlignedBuf[T]) {.inline.} =
  b.len = 0
