## Portable low-level bit hacks, alignment helpers, and compiler hints.
##
## Combines Nimony's portable hardware intrinsics (lowered natively on
## x86_64, AArch64, C/Clang, and WASM32) with Constantine's branchless
## alignment and prefetch idioms.

{.feature: "staticContracts".}

const
  CacheLineBytes* = 64
    ## Cache line size on x86_64 and Apple Silicon / AArch64 (also clean for WASM SIMD).
  CacheLineMask* = CacheLineBytes - 1

func ctz64*(x: uint64): int32 {.intrinsic: "Ctz", noSideEffect.}
  ## Count trailing zero bits of a non-zero 64-bit word.

func clz64*(x: uint64): int32 {.intrinsic: "Clz", noSideEffect.}
  ## Count leading zero bits of a non-zero 64-bit word.

func popcount64*(x: uint64): int32 {.intrinsic: "Popcount", noSideEffect.}
  ## Population count (Hamming weight) of a 64-bit word.

func clearLowestBit*(x: uint64): uint64 {.inline.} =
  ## Branchless Kernighan step: clears the least-significant set bit.
  result = x and (x - 1'u64)

func isPowerOfTwo*(n: int): bool {.inline.} =
  ## True iff `n` is a strictly positive power of two.
  result = n > 0 and (n and (n - 1)) == 0

func roundStepUp*(x: int; step: int): int {.inline,
    requires: x >= 0 and step > 0.} =
  ## Round `x` up to the next multiple of power-of-two `step`.
  result = (x + (step - 1)) and not (step - 1)

func nextCap*(cur, needed: int): int {.inline, requires: cur >= 0 and needed > 0,
    ensures: result >= needed.} =
  ## Geometric growth helper (2x doubling with 16-element floor), branch-light
  ## and safe against overflow on both 32-bit (WASM32) and 64-bit targets.
  var cap = if cur < 16: 16 else: cur
  let maxHalf = high(int) shr 1
  while cap < needed:
    {.invariant: cap >= 16.}
    if cap > maxHalf:
      return needed
    cap = cap + cap
  result = cap

const useCBuiltins = (defined(gcc) or defined(clang)) and
                     not defined(wasm32) and not defined(nimNativeBackend)

when useCBuiltins:
  func builtinPrefetch(p: pointer; rw, locality: cint) {.
      importc: "__builtin_prefetch", nodecl.}
  func builtinAssumeAligned(p: pointer; align: csize_t): pointer {.
      importc: "__builtin_assume_aligned", nodecl.}
  func builtinExpect(exp, c: clong): clong {.
      importc: "__builtin_expect", nodecl.}

func unlikely*(cond: bool): bool {.inline.} =
  ## Branch prediction hint for cold slow-paths (growth, reallocation, errors).
  when useCBuiltins:
    result = builtinExpect(clong(cond), 0.clong) != 0.clong
  else:
    result = cond

template prefetchRead*(p: pointer) =
  ## Software prefetch for read with high temporal locality (no-op on WASM/native).
  when useCBuiltins:
    builtinPrefetch(p, 0.cint, 3.cint)
  else:
    discard

template prefetchWrite*(p: pointer) =
  ## Software prefetch for write with high temporal locality (no-op on WASM/native).
  when useCBuiltins:
    builtinPrefetch(p, 1.cint, 3.cint)
  else:
    discard

func assumeAligned64*[T](p: ptr UncheckedArray[T]): ptr UncheckedArray[T] {.inline.} =
  ## Communicates our 64B alignment invariant to Clang/GCC auto-vectorizers.
  when useCBuiltins:
    result = cast[ptr UncheckedArray[T]](builtinAssumeAligned(cast[pointer](p), csize_t(CacheLineBytes)))
  else:
    result = p

proc fastCopyBytesImpl(dst, src: pointer; sz: int) {.inline.} =
  if sz == 16:
    let d = cast[ptr UncheckedArray[uint64]](dst)
    let s = cast[ptr UncheckedArray[uint64]](src)
    d[0] = s[0]
    d[1] = s[1]
  elif sz == 8:
    cast[ptr uint64](dst)[] = cast[ptr uint64](src)[]
  elif sz == 4:
    cast[ptr uint32](dst)[] = cast[ptr uint32](src)[]
  elif sz == 12:
    let d = cast[ptr UncheckedArray[uint32]](dst)
    let s = cast[ptr UncheckedArray[uint32]](src)
    d[0] = s[0]
    d[1] = s[1]
    d[2] = s[2]
  elif sz == 1:
    cast[ptr uint8](dst)[] = cast[ptr uint8](src)[]
  elif sz > 0:
    copyMem(dst, src, sz)

func fastCopyBytes*(dst, src: pointer; sz: int) {.inline, requires: sz >= 0.} =
  ## Inline word-sized copy avoiding libc `memcpy` call overhead for common
  ## small component sizes (1, 4, 8, 12, 16 bytes), matching `system.copyMem`
  ## effect semantics so callers keep static contract bounds across loops.
  {.cast(noSideEffect).}:
    fastCopyBytesImpl(dst, src, sz)
