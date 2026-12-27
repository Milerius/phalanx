## Negative compile-time proof test:
## Proves that Nimony's `{.feature: "staticContracts".}` REJECTS an out-of-range
## `ComponentId` or unproven index at compile time rather than silently allowing UB.

{.feature: "staticContracts".}

import phalanx

proc mustFailCompile() =
  # Out-of-bounds ComponentId (valid range is 0..255) must be rejected statically.
  let bad = ComponentId(300)
  discard singleMask(bad)

mustFailCompile()
