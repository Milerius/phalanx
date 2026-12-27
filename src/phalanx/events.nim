## Hybrid ECS Communication Layer:
##   1. `EventChannel[E]` (Bevy-style double-buffered 64B-aligned queues with
##      multi-reader `EventCursor`, zero per-frame allocations, SIMD-friendly).
##   2. `SignalBus[E]` (EnTT/Flecs-style synchronous zero-closure observer slots).
##
## Zero mutable globals; works identically on C/Clang, Native AArch64, and WASM32.

{.feature: "staticContracts".}

import ./intrinsics
import ./memory

const
  MaxSignalListeners* = 32

type
  EventChannel*[E] = object
    ## Double-buffered contiguous event queue. Events stay readable across
    ## two consecutive frame swaps so system execution order never drops events.
    buf0*: AlignedBuf[E]
    buf1*: AlignedBuf[E]
    active*: int       ## 0 or 1: which buffer receives new `send` calls
    epoch*: uint64     ## Monotonically incremented on each `swap`
    totalSent*: uint64

  EventCursor* = object
    ## Per-system reader position into an `EventChannel[E]`.
    lastEpoch*: uint64
    prevRead*: int
    currRead*: int

  SignalHandler*[E] = proc(ctx: nil pointer; ev: E) {.nimcall.}

  SignalSlot*[E] = object
    active*: bool
    handler*: nil SignalHandler[E]
    ctx*: nil pointer

  SignalBus*[E] = object
    ## Zero-allocation synchronous observer bus (up to 32 inline listeners).
    slots*: array[MaxSignalListeners, SignalSlot[E]]
    count*: int

func initEventChannel*[E](): EventChannel[E] =
  result = EventChannel[E](
    buf0: initAlignedBuf[E](),
    buf1: initAlignedBuf[E](),
    active: 0,
    epoch: 1'u64,
    totalSent: 0'u64
  )

func initEventCursor*(): EventCursor =
  result = EventCursor(lastEpoch: 0'u64, prevRead: 0, currRead: 0)

proc send*[E](ch: var EventChannel[E]; ev: E) {.inline.} =
  ## Appends `ev` to the current frame's 64B-aligned event buffer in O(1).
  if ch.active == 0:
    ch.buf0.push(ev)
  else:
    ch.buf1.push(ev)
  ch.totalSent = ch.totalSent + 1'u64

proc reserveActive*[E](ch: var EventChannel[E]; extra: int) {.inline, requires: extra >= 0.} =
  ## Pre-reserves capacity in the active buffer for zero-reallocation batch sends.
  if ch.active == 0:
    let cur = if ch.buf0.len < 0: 0 else: ch.buf0.len
    if cur <= high(int) - extra:
      ch.buf0.reserve(cur + extra)
  else:
    let cur = if ch.buf1.len < 0: 0 else: ch.buf1.len
    if cur <= high(int) - extra:
      ch.buf1.reserve(cur + extra)

type
  EventWriter*[E] = object
    ## Register-cached writer handle into the active 64B-aligned event buffer.
    ## Call `commit(w)` after a burst of `emit` calls to publish the new length.
    buf*: ptr AlignedBuf[E]
    data*: ptr UncheckedArray[E]
    len*: int
    cap*: int

proc growEventBuf*[E](b: ptr AlignedBuf[E]; curLen: int): ptr UncheckedArray[E] {.noinline.} =
  ## Cold growth path that never takes `addr w`, letting LLVM SROA keep `data`,
  ## `len`, and `cap` strictly in CPU registers across hot emission loops.
  b[].len = curLen
  if curLen >= 0 and curLen < high(int):
    b[].reserve(curLen + 1)
  result = cast[ptr UncheckedArray[E]](b[].data)

proc writer*[E](ch: var EventChannel[E]): EventWriter[E] {.inline.} =
  let b = if ch.active == 0: addr ch.buf0 else: addr ch.buf1
  if b[].cap == 0:
    b[].reserve(64)
  result = EventWriter[E](
    buf: b,
    data: cast[ptr UncheckedArray[E]](b[].data),
    len: b[].len,
    cap: b[].cap
  )

template emit*[E](w: var EventWriter[E]; ev: E) =
  ## Guaranteed-inlined O(1) append keeping `data`, `len`, and `cap` in registers
  ## with zero per-item nil checks and zero stack spills.
  let n = w.len
  if unlikely(n >= w.cap):
    w.data = growEventBuf(w.buf, n)
    w.cap = w.buf[].cap
  w.data[n] = ev
  w.len = n + 1

proc commit*[E](w: var EventWriter[E]) {.inline.} =
  ## Publishes buffered writes back into the `EventChannel`.
  w.buf[].len = w.len

proc swap*[E](ch: var EventChannel[E]) {.inline.} =
  ## Advances frame epoch: current buffer becomes previous, stale buffer clears
  ## in O(1) while retaining its allocated 64B-aligned capacity.
  if ch.active == 0:
    ch.active = 1
    ch.buf1.clear()
  else:
    ch.active = 0
    ch.buf0.clear()
  ch.epoch = ch.epoch + 1'u64

func pendingCount*[E](ch: EventChannel[E]): int {.inline, ensures: result >= 0.} =
  let a = if ch.buf0.len < 0: 0 else: ch.buf0.len
  let b = if ch.buf1.len < 0: 0 else: ch.buf1.len
  let sum = a + b
  if sum >= a:
    result = sum
  else:
    result = high(int)

iterator drainUnread*[E](ch: EventChannel[E]; cur: var EventCursor): E {.inline.} =
  ## Yields every event not yet observed by `cur` in exact FIFO order across
  ## previous and current frame buffers, advancing `cur` in place.
  if cur.lastEpoch != ch.epoch:
    if cur.lastEpoch + 1'u64 == ch.epoch:
      cur.prevRead = cur.currRead
    else:
      cur.prevRead = 0
    cur.currRead = 0
    cur.lastEpoch = ch.epoch

  # 1. Remaining events from previous frame buffer
  let prevLen = if ch.active == 0: ch.buf1.len else: ch.buf0.len
  let prevData = if ch.active == 0: ch.buf1.data else: ch.buf0.data
  if prevData != nil and cur.prevRead >= 0 and cur.prevRead < prevLen:
    let p = assumeAligned64(prevData)
    for i in cur.prevRead ..< prevLen:
      yield p[i]
    cur.prevRead = prevLen

  # 2. New events from current frame buffer
  let currLen = if ch.active == 0: ch.buf0.len else: ch.buf1.len
  let currData = if ch.active == 0: ch.buf0.data else: ch.buf1.data
  if currData != nil and cur.currRead >= 0 and cur.currRead < currLen:
    let p = assumeAligned64(currData)
    for i in cur.currRead ..< currLen:
      yield p[i]
    cur.currRead = currLen

func initSignalBus*[E](): SignalBus[E] =
  result = SignalBus[E](count: 0)
  for i in 0 ..< MaxSignalListeners:
    result.slots[i] = SignalSlot[E](active: false, handler: nil, ctx: nil)

proc connect*[E](bus: var SignalBus[E]; handler: SignalHandler[E];
                 ctx: nil pointer = nil): int {.inline,
    ensures: result >= -1 and result < MaxSignalListeners.} =
  ## Connects a listener in O(MaxSignalListeners). Returns handle index or -1 if full.
  for i in 0 ..< MaxSignalListeners:
    if not bus.slots[i].active:
      bus.slots[i] = SignalSlot[E](active: true, handler: handler, ctx: ctx)
      inc bus.count
      return i
  result = -1

proc disconnect*[E](bus: var SignalBus[E]; handle: int): bool {.inline.} =
  if handle < 0 or handle >= MaxSignalListeners:
    return false
  if not bus.slots[handle].active:
    return false
  bus.slots[handle] = SignalSlot[E](active: false, handler: nil, ctx: nil)
  dec bus.count
  result = true

proc emit*[E](bus: SignalBus[E]; ev: E) {.inline.} =
  ## Synchronous zero-allocation fan-out to all active listeners.
  for i in 0 ..< MaxSignalListeners:
    if bus.slots[i].active:
      let h = bus.slots[i].handler
      if h != nil:
        h(bus.slots[i].ctx, ev)
