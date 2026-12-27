## Phalanx: formally verified, 64B-aligned hybrid SoA + paged sparse-set ECS
## for Nimony (Native C/Clang, Native AArch64, and WASM32).

import phalanx/intrinsics
import phalanx/mask
import phalanx/entity
import phalanx/memory
import phalanx/table
import phalanx/sparse
import phalanx/world
import phalanx/query
import phalanx/events
import phalanx/scheduler
import phalanx/dsl

export intrinsics, mask, entity, memory, table, sparse, world, query,
       events, scheduler, dsl
