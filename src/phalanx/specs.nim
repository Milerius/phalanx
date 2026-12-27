## Executable formal specification predicates bound to Lean 4 definitions.
##
## Uses Nimony's `std/leanspec` (`{.feature: "externalProofs".}` + `{.lean.}`):
## every predicate is executable in unit/property tests AND mapped 1:1 to a
## machine-checked Lean 4 theorem in `proofs/lean/PhalanxProofs.lean`.

{.feature: "externalProofs".}

import std/leanspec
import ./mask
import ./entity
import ./sparse

func specNextGenNonZero*(g: uint32): bool {.lean: "Phalanx.nextGenNonZero".} =
  nextGeneration(g) != 0'u32

func specNextGenDistinct*(g: uint32): bool {.lean: "Phalanx.nextGenDistinct".} =
  nextGeneration(g) != g

func specMaskAddRemoveInverse*(m: ComponentMask; id: ComponentId): bool {.
    lean: "Phalanx.maskAddRemoveInverse".} =
  if hasBit(m, id):
    result = true
  else:
    result = withoutBit(withBit(m, id), id) == m

func specMaskAddIdempotent*(m: ComponentMask; id: ComponentId): bool {.
    lean: "Phalanx.maskAddIdempotent".} =
  withBit(withBit(m, id), id) == withBit(m, id)

func specMaskCommutative*(m: ComponentMask; a, b: ComponentId): bool {.
    lean: "Phalanx.maskCommutative".} =
  withBit(withBit(m, a), b) == withBit(withBit(m, b), a)

func specPageIndexRoundTrip*(slot: int): bool {.lean: "Phalanx.pageIndexRoundTrip".} =
  if slot < 0:
    return true
  let pageIdx = slot shr SparsePageShift
  let pageOff = slot and SparsePageMask
  result = pageOff >= 0 and pageOff < SparsePageSize and
           ((pageIdx shl SparsePageShift) + pageOff) == slot
