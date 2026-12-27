## Fixed-width 256-bit component bitmask and Boolean lattice operations.
##
## Occupies 32 bytes (half a cache line), requires zero heap allocation,
## and maps directly to 4 register-width `uint64` operations on native
## 64-bit and WASM32 targets alike.

{.feature: "staticContracts".}

import ./intrinsics

const
  MaxComponents* = 256
  MaskWords* = 4

type
  ComponentId* = range[0 .. MaxComponents - 1]
    ## Statically range-checked component type identifier.

  ComponentMask* = object
    words*: array[MaskWords, uint64]

func emptyMask*(): ComponentMask {.inline.} =
  result = ComponentMask(words: [0'u64, 0'u64, 0'u64, 0'u64])

func singleMask*(id: ComponentId): ComponentMask {.inline.} =
  result = emptyMask()
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  result.words[w] = 1'u64 shl b

func hasBit*(m: ComponentMask; id: ComponentId): bool {.inline.} =
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  result = (m.words[w] and (1'u64 shl b)) != 0'u64

func withBit*(m: ComponentMask; id: ComponentId): ComponentMask {.inline.} =
  result = m
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  result.words[w] = result.words[w] or (1'u64 shl b)

func withoutBit*(m: ComponentMask; id: ComponentId): ComponentMask {.inline.} =
  result = m
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  result.words[w] = result.words[w] and (not (1'u64 shl b))

func setBit*(m: var ComponentMask; id: ComponentId) {.inline.} =
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  m.words[w] = m.words[w] or (1'u64 shl b)

func clearBit*(m: var ComponentMask; id: ComponentId) {.inline.} =
  let w = int(id) shr 6
  let b = int(id) and 63
  {.assert: w >= 0 and w < MaskWords.}
  m.words[w] = m.words[w] and (not (1'u64 shl b))

func isEmpty*(m: ComponentMask): bool {.inline.} =
  result = (m.words[0] or m.words[1] or m.words[2] or m.words[3]) == 0'u64

func `==`*(a, b: ComponentMask): bool {.inline.} =
  let diff = (a.words[0] xor b.words[0]) or
             (a.words[1] xor b.words[1]) or
             (a.words[2] xor b.words[2]) or
             (a.words[3] xor b.words[3])
  result = diff == 0'u64

func containsAll*(sup, sub: ComponentMask): bool {.inline.} =
  ## True iff every bit set in `sub` is also set in `sup`.
  let miss = ((sup.words[0] and sub.words[0]) xor sub.words[0]) or
             ((sup.words[1] and sub.words[1]) xor sub.words[1]) or
             ((sup.words[2] and sub.words[2]) xor sub.words[2]) or
             ((sup.words[3] and sub.words[3]) xor sub.words[3])
  result = miss == 0'u64

func containsNone*(a, excl: ComponentMask): bool {.inline.} =
  ## True iff `a` and `excl` share no set bits.
  let overlap = (a.words[0] and excl.words[0]) or
                (a.words[1] and excl.words[1]) or
                (a.words[2] and excl.words[2]) or
                (a.words[3] and excl.words[3])
  result = overlap == 0'u64

func bitCount*(m: ComponentMask): int {.inline, ensures: result >= 0 and result <= MaxComponents.} =
  let c0 = int(popcount64(m.words[0]))
  let c1 = int(popcount64(m.words[1]))
  let c2 = int(popcount64(m.words[2]))
  let c3 = int(popcount64(m.words[3]))
  let total = c0 + c1 + c2 + c3
  if total < 0:
    result = 0
  elif total > MaxComponents:
    result = MaxComponents
  else:
    result = total

func maskHash*(m: ComponentMask): uint64 {.inline.} =
  ## Fast avalanche 64-bit hash (SplitMix64 finalizer) over the 4 words.
  var h = 0x9E3779B97F4A7C15'u64
  for i in 0 ..< MaskWords:
    var k = m.words[i] + 0x9E3779B97F4A7C15'u64
    k = (k xor (k shr 30'u64)) * 0xBF58476D1CE4E5B9'u64
    k = (k xor (k shr 27'u64)) * 0x94D049BB133111EB'u64
    k = k xor (k shr 31'u64)
    h = (h xor k) * 0x9E3779B97F4A7C15'u64 + 0x517CC1B727220A95'u64
  result = h

iterator setBits*(m: ComponentMask): ComponentId {.inline.} =
  ## Branchless hardware-CTZ iteration over every set component bit in order.
  for w in 0 ..< MaskWords:
    var word = m.words[w]
    let base = w shl 6
    while word != 0'u64:
      let bit = int(ctz64(word))
      if bit >= 0 and bit < 64:
        let id = base + bit
        if id >= 0 and id < MaxComponents:
          yield ComponentId(id)
      word = clearLowestBit(word)
